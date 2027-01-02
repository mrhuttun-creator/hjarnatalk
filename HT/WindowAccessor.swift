// MARK: - WindowAccessor.swift
import SwiftUI
import Cocoa

struct WindowAccessor: NSViewRepresentable {
    @ObservedObject var model: HTModel
    var onWindowBecomeKey: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(model: model, onWindowBecomeKey: onWindowBecomeKey)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            
            // The final title includes the window's position in the “Show HT
            // Main” menu, so seed it with the identifying prefix now and let
            // AppDelegate.refreshMainWindowTitles() finish it once registered.
            window.title = "Hjärna Talk (\(model.launchTimestamp))"

            // Register this physical window and its per-window model identity.
            HTWindowController.shared.register(
                window: window,
                modelID: model.windowID,
                launchTimestamp: model.launchTimestamp
            )
            
            // 3. Bind notification strictly to THIS physical NSWindow instance
            context.coordinator.setupObserver(for: window)
            
            if window.isKeyWindow {
                onWindowBecomeKey()
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.cleanup()
    }

    // MARK: - Coordinator for Lifetime & Observer Management
    class Coordinator {
        let model: HTModel
        let onWindowBecomeKey: () -> Void
        private var observerToken: NSObjectProtocol?
        private var closeObserverToken: NSObjectProtocol?
        private var resizeObserverToken: NSObjectProtocol?
        private weak var observedWindow: NSWindow?

        init(model: HTModel, onWindowBecomeKey: @escaping () -> Void) {
            self.model = model
            self.onWindowBecomeKey = onWindowBecomeKey
        }

        func setupObserver(for window: NSWindow) {
            guard observerToken == nil else { return }
            self.observedWindow = window

            observerToken = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                self?.onWindowBecomeKey()
                self?.syncWindowContentWidth()
            }

            resizeObserverToken = NotificationCenter.default.addObserver(
                forName: NSWindow.didResizeNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                self?.syncWindowContentWidth()
            }

            syncWindowContentWidth()

            // A closed window must not stay the routing target: its UUID would
            // reject captured text that belongs to the next main window.
            // Closing a window must also stop its recording: the speech
            // service is a singleton, so without this the microphone stayed
            // live (macOS indicator on) with no window listening to it.
            // Guarded by this model's own capture mode so closing an idle
            // window never interrupts another window's session.
            closeObserverToken = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                let windowID = self.model.windowID
                // Clear this window's capture-state entry synchronously. SwiftUI's
                // onChange may be torn down before the async stop below runs, so
                // without this the menu-bar icon stays "capturing" after close.
                NotificationCenter.default.post(
                    name: Notification.Name("HTCaptureStateChanged"),
                    object: CaptureStateChange(windowID: windowID, isCapturing: false)
                )
                WindowLinkState.shared.clearActiveWindow(windowID)
                Task { @MainActor [weak self] in
                    guard let self, self.model.captureMode != .idle else { return }
                    self.model.stopListening()
                }
            }
        }

        private func syncWindowContentWidth() {
            guard let window = observedWindow else { return }
            let width = window.contentLayoutRect.width
            Task { @MainActor [weak self] in
                self?.model.updateWindowContentWidth(width)
            }
        }

        func cleanup() {
            if let token = observerToken {
                NotificationCenter.default.removeObserver(token)
                observerToken = nil
            }
            if let token = closeObserverToken {
                NotificationCenter.default.removeObserver(token)
                closeObserverToken = nil
            }
            if let token = resizeObserverToken {
                NotificationCenter.default.removeObserver(token)
                resizeObserverToken = nil
            }
        }

        deinit {
            cleanup()
        }
    }
}
