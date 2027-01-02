import SwiftUI
import Observation
import OSLog

/// Uses TCC SPI in order to check/request system audio recording permission.
@Observable
final class AudioRecordingPermission {
    private let logger = Logger(
        subsystem: "HT",
        category: String(describing: AudioRecordingPermission.self)
    )

    enum Status: String {
        case unknown
        case denied
        case authorized
    }

    private(set) var status: Status = .unknown

    init() {
        #if ENABLE_TCC_SPI
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.refresh()
        }
        #endif // ENABLE_TCC_SPI

        refresh()
    }

    func refresh() {
        #if ENABLE_TCC_SPI
        logger.debug(#function)

        guard let preflight = Self.preflightSPI else {
            logger.fault("Preflight SPI missing")
            status = .unknown
            return
        }

        let result = preflight("kTCCServiceAudioCapture" as CFString, nil)

        if result == 1 {
            status = .denied
        } else if result == 0 {
            status = .authorized
        } else {
            status = .unknown
        }
        #else
        status = .unknown
        #endif // ENABLE_TCC_SPI
    }

    func request(completion: ((Status) -> Void)? = nil) {
        logger.debug(#function)
        refresh()
        completion?(status)
    }

    #if ENABLE_TCC_SPI
    private typealias PreflightFuncType = @convention(c) (CFString, CFDictionary?) -> Int

    /// `dlopen` handle to the TCC framework.
    private static let apiHandle: UnsafeMutableRawPointer? = {
        let tccPath = "/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC"

        guard let handle = dlopen(tccPath, RTLD_NOW) else {
            assertionFailure("dlopen failed")
            return nil
        }

        return handle
    }()

    /// `dlsym` function handle for `TCCAccessPreflight`.
    private static let preflightSPI: PreflightFuncType? = {
        guard let apiHandle else { return nil }

        let fnName = "TCCAccessPreflight"

        guard let funcSym = dlsym(apiHandle, fnName) else {
            assertionFailure("Couldn't find symbol")
            return nil
        }

        let fn = unsafeBitCast(funcSym, to: PreflightFuncType.self)

        return fn
    }()

    #endif // ENABLE_TCC_SPI
}
