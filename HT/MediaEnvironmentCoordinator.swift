//
//  MediaEnvironmentCoordinator.swift
//  HT
//
//  Created by Mikko Huttunen on 17.10.2026.
//

import Foundation
import Combine
import SwiftUI

@MainActor
final class MediaEnvironmentCoordinator: ObservableObject {
    static let shared = MediaEnvironmentCoordinator()

    /// Optional LAN address for the Panasonic TV power-on command. Empty by
    /// default so no personal network address is baked into the public source.
    /// Set locally with:
    /// `defaults write com.mikko.HT mediaWakeTargetIP -string '<TV-IP>'`
    @AppStorage("mediaWakeTargetIP") private var mediaWakeTargetIP: String = ""

    @Published var isLaunching = false
    @Published var launchError: String?
    @Published var showingError = false

    func launchTV(turnTVOn: Bool) async {
        guard !isLaunching else { return }
        isLaunching = true
        defer { isLaunching = false }

        if turnTVOn {
            let address = mediaWakeTargetIP.trimmingCharacters(in: .whitespacesAndNewlines)
            if !address.isEmpty {
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try Self.sendTVPowerToggle(to: address)
                    }.value
                } catch {
                    launchError = error.localizedDescription
                    showingError = true
                    return
                }

                // Allow the TV's network and mirroring services to wake up.
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }

        // The user selected either the power-on path or the already-on path.
        do {
            try await PanasonicMirrorAppAutomation.startMirroring()
            print("[MediaEnvironment] Panasonic mirroring started successfully.")
        } catch {
            launchError = error.localizedDescription
            showingError = true
        }
    }

    private nonisolated static func sendTVPowerToggle(to address: String) throws {
        let urlString = "http://\(address):55000/nrc/control_0"
        let soapBody = """
        <?xml version="1.0" encoding="utf-8"?>
        <s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">
          <s:Body>
            <u:X_SendKey xmlns:u="urn:panasonic-com:service:p00NetworkControl:1">
              <X_KeyEvent>NRC_POWER-ONOFF</X_KeyEvent>
            </u:X_SendKey>
          </s:Body>
        </s:Envelope>
        """

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = [
            "--fail", "--silent", "--show-error", "--max-time", "5",
            "-X", "POST",
            "-H", "Content-Type: text/xml; charset=\"utf-8\"",
            "-H", "SOAPACTION: \"urn:panasonic-com:service:p00NetworkControl:1#X_SendKey\"",
            "-d", soapBody,
            urlString
        ]
        let errorPipe = Pipe()
        process.standardError = errorPipe
        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let errorData = errorPipe.fileHandleForReading.readDataToEndOfFile()
            let details = String(data: errorData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            throw TVControlError.commandFailed(
                details?.isEmpty == false ? details! : "curl exited with status \(process.terminationStatus)."
            )
        }
    }
}

private enum TVControlError: LocalizedError {
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .commandFailed(let details):
            return "HT couldn't send the Panasonic TV power command: \(details)"
        }
    }
}
