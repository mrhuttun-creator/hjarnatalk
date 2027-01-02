import AppKit
import SwiftUI
import Combine

@MainActor
final class HTWindowController: ObservableObject {

    static let shared = HTWindowController()

    private final class WeakWindowReference {
        weak var value: NSWindow?

        init(_ value: NSWindow) {
            self.value = value
        }
    }

    private weak var window: NSWindow?
    private var windowToModelMap: [ObjectIdentifier: UUID] = [:]
    private var windowLaunchTimestamps: [ObjectIdentifier: String] = [:]
    private var registeredWindowOrder: [ObjectIdentifier] = []
    private var registeredWindowsByID: [ObjectIdentifier: WeakWindowReference] = [:]
    private var closeObserversByID: [ObjectIdentifier: NSObjectProtocol] = [:]

    var registeredWindows: [NSWindow] {
        registeredWindowOrder.compactMap { registeredWindowsByID[$0]?.value }
    }

    func register(window: NSWindow?) {
        guard let window else { return }

        let identifier = ObjectIdentifier(window)
        if registeredWindowsByID[identifier] == nil {
            registeredWindowOrder.append(identifier)
            registeredWindowsByID[identifier] = WeakWindowReference(window)

            closeObserversByID[identifier] = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak window] _ in
                guard let window else { return }
                Task { @MainActor in
                    HTWindowController.shared.unregister(window: window)
                }
            }

            NotificationCenter.default.post(
                name: Notification.Name("HTWindowRegistryDidChange"),
                object: nil
            )
        }

        self.window = window
    }

    func register(window: NSWindow, modelID: UUID, launchTimestamp: String) {
        // Store the identifying metadata before registration posts the change
        // notification that refreshes titles; the observer must be able to read
        // this window's timestamp.
        windowToModelMap[ObjectIdentifier(window)] = modelID
        windowLaunchTimestamps[ObjectIdentifier(window)] = launchTimestamp
        register(window: window)
    }

    func modelID(for window: NSWindow) -> UUID? {
        windowToModelMap[ObjectIdentifier(window)]
    }

    func launchTimestamp(for window: NSWindow) -> String? {
        windowLaunchTimestamps[ObjectIdentifier(window)]
    }

    func unregister(window: NSWindow) {
        let identifier = ObjectIdentifier(window)
        let wasRegistered = registeredWindowsByID.removeValue(forKey: identifier) != nil
        registeredWindowOrder.removeAll { $0 == identifier }
        windowToModelMap.removeValue(forKey: identifier)
        windowLaunchTimestamps.removeValue(forKey: identifier)

        if let observer = closeObserversByID.removeValue(forKey: identifier) {
            NotificationCenter.default.removeObserver(observer)
        }

        if self.window === window {
            self.window = registeredWindows.last
        }

        if wasRegistered {
            NotificationCenter.default.post(
                name: Notification.Name("HTWindowRegistryDidChange"),
                object: nil
            )
        }
    }

}
