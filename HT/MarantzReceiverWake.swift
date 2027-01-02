import Foundation

/// Finds the CINEMA 70s AirPlay service on the local network and sends its
/// Denon/Marantz main-zone power-on command. Bonjour provides the current host.
enum MarantzReceiverWake {
    static func wake() async throws {
        let host = try await MarantzAirPlayBrowser().findReceiverHost()
        try await sendPowerOn(to: host)
    }

    private static func sendPowerOn(to host: String) async throws {
        for port in [80, 8080] {
            var components = URLComponents()
            components.scheme = "http"
            components.host = host
            components.port = port
            components.path = "/goform/formiPhoneAppPower.xml"
            components.percentEncodedQuery = "1+PowerOn"
            guard let url = components.url else { throw MarantzWakeError.invalidAddress }

            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 2
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                if let response = response as? HTTPURLResponse,
                   (200..<300).contains(response.statusCode) {
                    return
                }
            } catch {
                continue
            }
        }
        throw MarantzWakeError.commandRejected
    }
}

@MainActor
private final class MarantzAirPlayBrowser: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private var browsers: [NetServiceBrowser] = []
    private var resolvingServices: Set<NetService> = []
    private var continuation: CheckedContinuation<String, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var failedSearches: Set<ObjectIdentifier> = []

    func findReceiverHost() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            browsers = ["_airplay._tcp.", "_raop._tcp."].map { serviceType in
                let browser = NetServiceBrowser()
                browser.delegate = self
                // Pass empty string "" for default local domain discovery
                browser.searchForServices(ofType: serviceType, inDomain: "")
                return browser
            }
            timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(7))
                self?.finish(.failure(MarantzWakeError.receiverNotFound))
            }
        }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        // Resolve candidate services first before inspecting TXT records
        resolvingServices.insert(service)
        service.delegate = self
        service.resolve(withTimeout: 4)
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        let advertisedValues = sender.txtRecordData().map {
            NetService.dictionary(fromTXTRecord: $0).values.compactMap {
                String(data: $0, encoding: .utf8)
            }.joined(separator: " ")
        } ?? ""

        let searchableName = "\(sender.name) \(advertisedValues)"

        // Filter AFTER resolution when txtRecordData and hostName are populated
        guard searchableName.localizedCaseInsensitiveContains("Marantz")
                || searchableName.localizedCaseInsensitiveContains("CINEMA")
                || searchableName.localizedCaseInsensitiveContains("70S") else { return }

        guard var host = sender.hostName, !host.isEmpty else { return }

        // Clean trailing dots for standard mDNS host resolution
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if !host.hasSuffix(".local") {
            host += ".local"
        }

        finish(.success(host))
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        resolvingServices.remove(sender)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        failedSearches.insert(ObjectIdentifier(browser))
        if failedSearches.count == browsers.count {
            finish(.failure(MarantzWakeError.discoveryFailed))
        }
    }

    private func finish(_ result: Result<String, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        browsers.forEach { $0.stop() }
        browsers.removeAll()
        resolvingServices.forEach { $0.stop() }
        resolvingServices.removeAll()
        continuation.resume(with: result)
    }
}

enum MarantzWakeError: LocalizedError {
    case discoveryFailed
    case receiverNotFound
    case invalidAddress
    case commandRejected

    var errorDescription: String? {
        switch self {
        case .discoveryFailed:
            return "HT couldn't search the local network for AirPlay receivers. Check HT's Local Network permission."
        case .receiverNotFound:
            return "HT couldn't find the AirPlay service for the Marantz CINEMA 70s on the local network."
        case .invalidAddress:
            return "HT found the Marantz but couldn't read its network address."
        case .commandRejected:
            return "The Marantz didn't accept the network power-on request."
        }
    }
}
