import SwiftUI
import Cocoa
import Combine
import ScreenCaptureKit
import ApplicationServices

// MARK: - Build identification shown in window titles and the menu bar
enum HTBuildInfo {
    private static let infoDictionary = Bundle.main.infoDictionary

    static let version: String = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    static let build: String = infoDictionary?["CFBundleVersion"] as? String ?? "?"

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd.MM.yyyy HH:mm"
        return formatter
    }()

    /// Newest modification time among the app's executables. Xcode replaces
    /// these files on every rebuild (including the debug dylib), so this works
    /// as a build timestamp without any extra build script.
    static let builtAt: Date? = {
        let fm = FileManager.default
        var newest: Date?

        func consider(_ url: URL) {
            guard let attributes = try? fm.attributesOfItem(atPath: url.path),
                  let date = attributes[.modificationDate] as? Date else { return }
            if let current = newest {
                if date > current { newest = date }
            } else {
                newest = date
            }
        }

        if let executableURL = Bundle.main.executableURL { consider(executableURL) }
        let macOSFolder = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS")
        if let files = try? fm.contentsOfDirectory(at: macOSFolder, includingPropertiesForKeys: nil) {
            files.forEach(consider)
        }
        consider(Bundle.main.bundleURL)
        return newest
    }()

    static var dateLabel: String {
        guard let builtAt = builtAt else { return "date unknown" }
        return dateFormatter.string(from: builtAt)
    }

    /// Example: v1.1 (2) · 20.11.2026 12:14
    static var shortLabel: String { "v\(version) (\(build)) · \(dateLabel)" }
    static var fullLabel: String { "Hjärna Talk \(shortLabel)" }
}

/// Opens the behavior-ordered keyboard shortcut reference from the menu bar.
private struct MenuBarShortcutsButton: View {
    var body: some View {
        Button("Keyboard Shortcuts…") {
            HotkeyReferenceWindowController.shared.show()
        }
        .help("Show all hotkeys ordered by behavior for Global, HT Main, Phrase Vault, and TV Display")
    }
}

// MARK: - App Delegate for Window & Dock Management
class AppDelegate: NSObject, NSApplicationDelegate {
    static var sharedOpenWindow: (() -> Void)?
    private var eventMonitor: Any?
    private var windowObservers: [NSObjectProtocol] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Force HT to stay in dark mode regardless of macOS Appearance setting.
        NSApp.appearance = NSAppearance(named: .darkAqua)

        // Bind the global hotkey at launch so it cannot be dead just because no
        // SwiftUI window has appeared yet.
        bindGlobalInputHandlers()

        // The global Carbon hotkey captures the selection before activating HT.
        // A local monitor here would bring the main window forward too early,
        // stealing focus from the selected text (including text in the Explorer).
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Cmd+X in an HT Main window means Clear All (same confirmation
            // as the toolbar button) — unless an editable text view has a
            // selection to cut, in which case it remains Cut. Checking the
            // selection rather than mere first-responder status matters
            // because an Area editor keeps first responder after clicking
            // tabs/buttons, even when the user is no longer editing there.
            if let window = event.window, window.isKeyWindow,
               event.keyCode == 7, // X (kVK_ANSI_X)
               event.modifierFlags.contains(.command),
               event.modifierFlags.intersection([.option, .control, .shift]).isEmpty {
                let title = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let isMainHTWindow = title.hasPrefix("Hjärna Talk") || title == "HT"
                let responder = window.firstResponder
                let hasCuttableSelection: Bool
                if let textView = responder as? NSTextView {
                    hasCuttableSelection = textView.isEditable && textView.selectedRange.length > 0
                } else if let textField = responder as? NSTextField, textField.isEditable {
                    hasCuttableSelection = ((textField.currentEditor() as? NSTextView)?.selectedRange.length ?? 0) > 0
                } else {
                    hasCuttableSelection = false
                }
                if isMainHTWindow, !hasCuttableSelection {
                    NotificationCenter.default.post(
                        name: Notification.Name("HTRemoteCommand"),
                        object: "CLEAR_ALL"
                    )
                    return nil
                }
            }

            // Cmd+Shift+A in an HT Main window: one-time AI translation of
            // Area A (same action as the sparkles button). No text-editing
            // function is displaced, so unlike Cmd+X this also works while
            // editing.
            if let window = event.window, window.isKeyWindow,
               event.keyCode == 0, // A (kVK_ANSI_A)
               event.modifierFlags.contains(.command),
               event.modifierFlags.contains(.shift),
               event.modifierFlags.intersection([.option, .control]).isEmpty {
                let title = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let isMainHTWindow = title.hasPrefix("Hjärna Talk") || title == "HT"
                if isMainHTWindow {
                    NotificationCenter.default.post(
                        name: Notification.Name("HTRemoteCommand"),
                        object: "AI_TRANSLATE_ONCE"
                    )
                    return nil
                }
            }

            // Cmd+A in an HT Main window speaks Area A, unless an editable
            // text view/field has focus (where it stays native Select All).
            if let window = event.window, window.isKeyWindow,
               event.keyCode == 0, // A (kVK_ANSI_A)
               event.modifierFlags.contains(.command),
               event.modifierFlags.intersection([.option, .control, .shift]).isEmpty {
                let title = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let isMainHTWindow = title.hasPrefix("Hjärna Talk") || title == "HT"
                let isEditingText: Bool
                if let textView = window.firstResponder as? NSTextView {
                    isEditingText = textView.isEditable
                } else if let field = window.firstResponder as? NSTextField {
                    isEditingText = field.isEditable
                } else {
                    isEditingText = false
                }
                if isMainHTWindow, !isEditingText,
                   let targetID = MainActor.assumeIsolated({ HTWindowController.shared.modelID(for: window) }) {
                    NotificationCenter.default.post(
                        name: Notification.Name("HTWindowCommand"),
                        object: HTWindowCommand(command: "SPEAK_AREA_A", targetWindowID: targetID)
                    )
                    return nil
                }
            }

            // Cmd+B in an HT Main window speaks Area B (plain-text editors
            // do not use Bold, so this does not displace any native action).
            if let window = event.window, window.isKeyWindow,
               event.keyCode == 11, // B (kVK_ANSI_B)
               event.modifierFlags.contains(.command),
               event.modifierFlags.intersection([.option, .control, .shift]).isEmpty {
                let title = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let isMainHTWindow = title.hasPrefix("Hjärna Talk") || title == "HT"
                if isMainHTWindow,
                   let targetID = MainActor.assumeIsolated({ HTWindowController.shared.modelID(for: window) }) {
                    NotificationCenter.default.post(
                        name: Notification.Name("HTWindowCommand"),
                        object: HTWindowCommand(command: "SPEAK_AREA_B", targetWindowID: targetID)
                    )
                    return nil
                }
            }

            // Local fallback for ⌥A / ⌥B (normally claimed as global Carbon
            // hotkeys by GlobalInputManager). Speaks Area A / B in HT Main
            // even while an editor has focus.
            if let window = event.window, window.isKeyWindow,
               event.modifierFlags.contains(.option),
               event.modifierFlags.intersection([.command, .control, .shift]).isEmpty,
               (event.keyCode == 0 || event.keyCode == 11),
               let targetID = MainActor.assumeIsolated({ HTWindowController.shared.modelID(for: window) }) {
                let title = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
                let isMainHTWindow = title.hasPrefix("Hjärna Talk") || title == "HT"
                if isMainHTWindow {
                    NotificationCenter.default.post(
                        name: Notification.Name("HTWindowCommand"),
                        object: HTWindowCommand(
                            command: event.keyCode == 0 ? "SPEAK_AREA_A" : "SPEAK_AREA_B",
                            targetWindowID: targetID
                        )
                    )
                    return nil
                }
            }

            // ⌘M is handled globally by GlobalInputManager's Carbon hotkey
            // (it consumes the key event, so it never reaches this local
            // monitor). That handler posts TOGGLE_MIC when an HT Main window
            // is key and TOGGLE_SYSTEM_AUDIO otherwise. Minimize stays
            // available via the yellow button and the Window menu.

            // Arrow keys can carry the Function flag on Mac keyboards (and the
            // NumericPad flag on compact keyboards). They are still plain
            // navigation keys for these windows. All Option-modified YouTube
            // shortcuts (⌥←/⌥→/⌥Space) are owned by GlobalInputManager's
            // monitors, so this handler sees only unmodified HT keys.
            guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
                  let window = event.window,
                  window.isKeyWindow else {
                return event
            }

            let title = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let isPhraseVault = title.hasPrefix("Phrase Vault")
            let isMainHTWindow = title.hasPrefix("Hjärna Talk") || title == "HT"
            let isTVDisplay = title == "TV Display"
            guard isPhraseVault || isMainHTWindow || isTVDisplay else { return event }

            // The app-wide monitor runs before the Explorer's SwiftUI view can
            // see key events. Give Up/Down to the active Explorer first so the
            // Area A history handler below cannot consume them in the background.
            if isMainHTWindow,
               let explorerSessionID = HTExplorerKeyboardRouter.activeSessionID {
                let offset: Int
                switch event.keyCode {
                case 126: offset = -1 // Up Arrow
                case 125: offset = 1  // Down Arrow
                default: offset = 0
                }

                if offset != 0 {
                    NotificationCenter.default.post(
                        name: .htExplorerArrowNavigation,
                        object: explorerSessionID,
                        userInfo: ["offset": offset]
                    )
                    return nil
                }
            }

            // Preserve native cursor movement and space insertion while a PV
            // editor, including a SwiftUI TextEditor field editor, has focus.
            if isPhraseVault {
                let responder = window.firstResponder
                if (responder as? NSTextView)?.isEditable == true ||
                    (responder as? NSTextField)?.isEditable == true {
                    return event
                }
            }

            // In HT Main, only route playlist and Area A history keys when an
            // editable text view is not active. This keeps Area A/B, Notes, and
            // text fields usable.
            if isMainHTWindow {
                let responder = window.firstResponder
                if (responder as? NSTextView)?.isEditable == true ||
                    (responder as? NSTextField)?.isEditable == true {
                    return event
                }
            }

            // Esc exits HT Main chunk step mode only while that window is in
            // it; everywhere else it stays native (popover dismissal etc.).
            if event.keyCode == 53, isMainHTWindow {
                let windowID = MainActor.assumeIsolated {
                    HTWindowController.shared.modelID(for: window)
                }
                if let windowID,
                   MainActor.assumeIsolated({ WindowLinkState.shared.isChunkStepActive(windowID: windowID) }) {
                    NotificationCenter.default.post(
                        name: Notification.Name("HTRemoteCommand"),
                        object: "STEP_MODE_EXIT"
                    )
                    return nil
                }
                return event
            }

            let command: String?
            switch event.keyCode {
            case 123: command = isMainHTWindow ? "STEP_CHUNK_PREV" : "PREV" // Left Arrow
            case 124: command = isMainHTWindow ? "STEP_CHUNK_NEXT" : "NEXT" // Right Arrow
            case 126: // Up Arrow: previous phrase
                command = isMainHTWindow ? "PHRASE_PREV" : "PREV"
            case 125: // Down Arrow: next phrase
                command = isMainHTWindow ? "PHRASE_NEXT" : "NEXT"
            case 49 where isTVDisplay: command = "TOGGLE" // TV Display: playlist playback
            case 18 where !isMainHTWindow: command = "REPEAT_1" // 1
            case 19 where !isMainHTWindow: command = "REPEAT_2" // 2
            case 20 where !isMainHTWindow: command = "REPEAT_3" // 3
            case 35 where !isMainHTWindow: command = "PIMSLEUR" // P
            default: command = nil
            }

            guard let command else { return event }
            NotificationCenter.default.post(name: Notification.Name("HTRemoteCommand"), object: command)
            return nil
        }

        // Diagnostic Global Window Notification Observers
        let center = NotificationCenter.default
        let queue = OperationQueue.main
        
        windowObservers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: queue) { notif in
            if let window = notif.object as? NSWindow {
                let title = window.title
                let isHTWindow = title.hasPrefix("Hjärna Talk") || title == "HT"
                if isHTWindow {
                    let timestamp = ISO8601DateFormatter().string(from: Date())
                    print("[\(timestamp)] --- LIFECYCLE: windowWillClose ---")
                    print("Title: '\(title)' | Number: \(window.windowNumber) | Class: \(window.className)")
                    print("Call Stack:")
                    Thread.callStackSymbols.prefix(10).forEach { print("  \($0)") }
                }
            }
        })
        
        windowObservers.append(center.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: queue) { notif in
            if let window = notif.object as? NSWindow, window.title.hasPrefix("Hjärna Talk") || window.title == "HT" {
                let timestamp = ISO8601DateFormatter().string(from: Date())
                print("[\(timestamp)] --- LIFECYCLE: windowDidResignKey for '\(window.title)' (#\(window.windowNumber)) ---")
            }
        })
        
        windowObservers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: queue) { notif in
            if let window = notif.object as? NSWindow, window.title.hasPrefix("Hjärna Talk") || window.title == "HT" {
                let timestamp = ISO8601DateFormatter().string(from: Date())
                print("[\(timestamp)] --- LIFECYCLE: windowDidBecomeKey for '\(window.title)' (#\(window.windowNumber)) ---")
            }
        })

        windowObservers.append(center.addObserver(forName: NSWindow.didResignMainNotification, object: nil, queue: queue) { notif in
            if let window = notif.object as? NSWindow, window.title.hasPrefix("Hjärna Talk") || window.title == "HT" {
                let timestamp = ISO8601DateFormatter().string(from: Date())
                print("[\(timestamp)] --- LIFECYCLE: windowDidResignMain for '\(window.title)' (#\(window.windowNumber)) ---")
            }
        })

        windowObservers.append(center.addObserver(forName: NSWindow.didBecomeMainNotification, object: nil, queue: queue) { notif in
            if let window = notif.object as? NSWindow, window.title.hasPrefix("Hjärna Talk") || window.title == "HT" {
                let timestamp = ISO8601DateFormatter().string(from: Date())
                print("[\(timestamp)] --- LIFECYCLE: windowDidBecomeMain for '\(window.title)' (#\(window.windowNumber)) ---")
            }
        })

        // Titles show the same positional number as “Show HT Main”, so refresh
        // them whenever a window is registered or removed.
        windowObservers.append(center.addObserver(forName: Notification.Name("HTWindowRegistryDidChange"), object: nil, queue: queue) { [weak self] _ in
            self?.refreshMainWindowTitles()
        })

        if !NSApp.windows.contains(where: { $0.canBecomeKey && !$0.title.contains("Vault") }) {
            DispatchQueue.main.async {
                NSApp.activate(ignoringOtherApps: true)
                AppDelegate.sharedOpenWindow?()
            }
        }
    }
    
    func applicationWillTerminate(_ notification: Notification) {
        GlobalInputManager.shared.unregisterClipHotKeys()
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
        windowObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    // MARK: - Global capture routing

    private func bindGlobalInputHandlers() {
        let inputManager = GlobalInputManager.shared
        let linkState = WindowLinkState.shared

        inputManager.onInputCaptured = { [weak self] capturedText in
            DispatchQueue.main.async {
                guard let self else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(capturedText, forType: .string)

                self.showMainWindow()
                linkState.requestAreaA(.text(capturedText))
            }
        }

        inputManager.onActivateAndFocusAreaA = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.showMainWindow()
                linkState.requestAreaA(.focusOnly)
            }
        }

        inputManager.onAccessibilityRequired = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.showMainWindow()
                self.presentAccessibilityRequiredAlert()
            }
        }
    }

    private func presentAccessibilityRequiredAlert() {
        let alert = NSAlert()
        alert.messageText = "HT can’t read the selected text"
        alert.informativeText = """
        Quick capture needs Accessibility access. Open System Settings → Privacy & Security → Accessibility, enable HT, then relaunch HT.

        If HT is already listed and enabled, turn it off and on again, then relaunch HT.
        """
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Open Settings")
        alert.addButton(withTitle: "Later")

        if alert.runModal() == .alertFirstButtonReturn {
            // This is the supported way to both open the Accessibility pane and
            // register HT in its list when it is not there yet.
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        }
    }

    static func mainTranslatorWindows() -> [NSWindow] {
        HTWindowController.shared.registeredWindows.filter { window in
            let title = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let isStatusWindow = window.className.contains("Status") || window.className.contains("TUINS")
            let isMainTranslator = title == "HT" || (title.hasPrefix("Hjärna Talk") && !title.contains("Instance"))
            return window.canBecomeKey && !isStatusWindow && isMainTranslator
        }
    }

    static func phraseVaultWindows() -> [NSWindow] {
        NSApp.windows.filter { window in
            let title = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return window.canBecomeKey && title.hasPrefix("Phrase Vault")
        }
    }

    @objc func showMainWindow() {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        print("[\(timestamp)] --- SHOW MAIN ENTER ---")
        for window in NSApp.windows {
            let title = window.title
            if title.hasPrefix("Hjärna Talk") || title == "HT" {
                print("Title: '\(title)' | Number: \(window.windowNumber) | Visible: \(window.isVisible) | Key: \(window.isKeyWindow) | Main: \(window.isMainWindow) | Miniaturized: \(window.isMiniaturized) | CanBecomeKey: \(window.canBecomeKey) | Class: \(window.className)")
            }
        }

        let mainWindows = Self.mainTranslatorWindows()

        // From another app no HT window is key, so fall back to the translator
        // window the user was last working in rather than the oldest one.
        // `activeWindowID` is kept current by WindowAccessor when a window
        // becomes key and cleared when it closes.
        let lastActiveWindow = mainWindows.first { window in
            guard let activeWindowID = WindowLinkState.shared.activeWindowID,
                  let modelID = HTWindowController.shared.modelID(for: window) else {
                return false
            }
            return modelID == activeWindowID
        }

        let targetWindow = mainWindows.first(where: { $0.isVisible && $0.isKeyWindow }) ??
                           lastActiveWindow ??
                           mainWindows.first(where: { $0.isVisible }) ??
                           mainWindows.first
        
        if let window = targetWindow {
            print("[\(timestamp)] --- SHOW MAIN BRANCH: Existing window selected (#\(window.windowNumber)) | visible: \(window.isVisible) ---")
            showSpecificMainWindow(window)
        } else {
            let ts = ISO8601DateFormatter().string(from: Date())
            print("[\(ts)] --- SHOW MAIN BRANCH: Fallback openWindow invoked (targetWindow was nil) ---")
            Thread.callStackSymbols.prefix(10).forEach { print("  \($0)") }
            
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.async {
                if let openWindow = AppDelegate.sharedOpenWindow {
                    openWindow()
                } else {
                    NotificationCenter.default.post(name: Notification.Name("OpenNewMainWindow"), object: nil)
                }
            }
        }
        print("--- SHOW MAIN EXIT ---")
    }

    func showSpecificMainWindow(_ window: NSWindow) {
        guard Self.mainTranslatorWindows().contains(where: { $0 === window }) else {
            showMainWindow()
            return
        }
        if let modelID = HTWindowController.shared.modelID(for: window) {
            WindowLinkState.shared.activeWindowID = modelID
        }
        NSApp.activate(ignoringOtherApps: true)
        window.collectionBehavior.remove(.canJoinAllSpaces)
        window.collectionBehavior.insert(.moveToActiveSpace)
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
    }

    /// Keep every HT Main title aligned with the positional number used by the
    /// “Show HT Main” menu. Numbers shift when an earlier window closes.
    func refreshMainWindowTitles() {
        for (index, window) in Self.mainTranslatorWindows().enumerated() {
            guard let launchTimestamp = HTWindowController.shared.launchTimestamp(for: window) else { continue }
            let title = "Hjärna Talk \(index + 1) (\(launchTimestamp))"
            if window.title != title {
                window.title = title
            }
        }
    }

    func showPhraseVaultWindow(_ window: NSWindow) {
        guard Self.phraseVaultWindows().contains(where: { $0 === window }) else { return }
        NSApp.activate(ignoringOtherApps: true)
        window.collectionBehavior.remove(.canJoinAllSpaces)
        window.collectionBehavior.insert(.moveToActiveSpace)
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
    }

    func closeSpecificMainWindow(_ window: NSWindow) {
        guard Self.mainTranslatorWindows().contains(where: { $0 === window }) else { return }
        window.performClose(nil)
    }

    func closeAllMainWindows() {
        Self.mainTranslatorWindows().forEach { $0.performClose(nil) }
    }

    func copySpecificWindowScreenshotToClipboard(_ window: NSWindow) {
        let isPhraseVault = window.title.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("Phrase Vault")
        guard window.isVisible,
              Self.mainTranslatorWindows().contains(where: { $0 === window }) || isPhraseVault else { return }

        window.collectionBehavior.remove(.canJoinAllSpaces)
        window.collectionBehavior.insert(.moveToActiveSpace)
        if window.isMiniaturized {
            window.deminiaturize(nil as Any?)
        }
        window.orderFront(nil as Any?)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            guard window.isVisible else { return }
            self.captureWindowToClipboard(window)
        }
    }

    private func captureWindowToClipboard(_ window: NSWindow) {
        Task {
            do {
                guard window.isVisible else { return }
                let targetWindowID = CGWindowID(window.windowNumber)
                let targetFrameSize = window.frame.size
                let targetScale = window.backingScaleFactor
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let scWindow = content.windows.first(where: { $0.windowID == targetWindowID }) else { return }
                
                let filter = SCContentFilter(desktopIndependentWindow: scWindow)
                let config = SCStreamConfiguration()
                config.width = max(1, Int(targetFrameSize.width * targetScale))
                config.height = max(1, Int(targetFrameSize.height * targetScale))
                config.pixelFormat = kCVPixelFormatType_32BGRA
                
                let cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                let image = NSImage(cgImage: cgImage, size: targetFrameSize)
                
                DispatchQueue.main.async {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.writeObjects([image])
                }
            } catch {
                print("Failed to capture window via ScreenCaptureKit: \(error)")
            }
        }
    }
}

// MARK: - Observable Window Poll Helper for MenuBarExtra
class WindowListObserver: ObservableObject {
    @Published var trigger = false
    private var observers: [NSObjectProtocol] = []
    
    init() {
        let center = NotificationCenter.default
        let queue = OperationQueue.main

        let notifications: [Notification.Name] = [
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSApplication.didHideNotification,
            NSApplication.didUnhideNotification,
            Notification.Name("HTWindowRegistryDidChange")
        ]

        observers = notifications.map { name in
            center.addObserver(forName: name, object: nil, queue: queue) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.trigger.toggle()
                }
            }
        }
    }

    deinit {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }
}

struct CaptureStateChange {
    let windowID: UUID
    let isCapturing: Bool
}

struct HTWindowCommand {
    let command: String
    let targetWindowID: UUID
}

/// Authoritative capture state: a set of window IDs currently listening.
/// Keyed by window so an idle window can never clear another's state, and a
/// close can remove its own entry even if SwiftUI's onChange is torn down.
class CaptureStateTracker: ObservableObject {
    static let shared = CaptureStateTracker()

    @Published private(set) var capturingWindowIDs: Set<UUID> = []
    var isAnyCapturing: Bool { !capturingWindowIDs.isEmpty }

    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(forName: Notification.Name("HTCaptureStateChanged"), object: nil, queue: .main) { [weak self] notification in
            guard let self, let change = notification.object as? CaptureStateChange else { return }
            if change.isCapturing {
                self.capturingWindowIDs.insert(change.windowID)
            } else {
                self.capturingWindowIDs.remove(change.windowID)
            }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}

// MARK: - Main Application Struct
@main
struct HTApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    
    @StateObject private var inputManager = GlobalInputManager.shared
    @StateObject private var model = HTModel()
    @StateObject private var windowObserver = WindowListObserver()
    @StateObject private var remoteSession = HTRemoteSession()
    
    @StateObject private var captureTracker = CaptureStateTracker.shared

    var body: some Scene {
        WindowGroup(id: "main_window") {
            ContentView()
                .preferredColorScheme(.dark)
                .environmentObject(model)
                .onChange(of: scenePhase) { oldPhase, newPhase in
                    let timestamp = ISO8601DateFormatter().string(from: Date())
                    print("[\(timestamp)] --- SCENE PHASE CHANGED: \(oldPhase) -> \(newPhase) ---")
                }
                .onAppear {
                    AppDelegate.sharedOpenWindow = {
                        let timestamp = ISO8601DateFormatter().string(from: Date())
                        print("[\(timestamp)] --- OPEN/CREATE TRIGGER: sharedOpenWindow closure called ---")
                        Thread.callStackSymbols.prefix(10).forEach { print("  \($0)") }
                        openWindow(id: "main_window")
                    }
                    remoteSession.onCommandReceived = { command in
                        NotificationCenter.default.post(
                            name: Notification.Name("HTRemoteCommand"),
                            object: command
                        )
                    }
                    remoteSession.start()
                    NotificationCenter.default.addObserver(forName: Notification.Name("OpenNewMainWindow"), object: nil, queue: .main) { _ in
                        let timestamp = ISO8601DateFormatter().string(from: Date())
                        print("[\(timestamp)] --- OPEN/CREATE TRIGGER: OpenNewMainWindow notification received ---")
                        Thread.callStackSymbols.prefix(10).forEach { print("  \($0)") }
                        createNewTranslatorWindow()
                    }
                }
        }
        .defaultSize(width: 520, height: 380)
        // Not .contentSize: with content-size resizability the window frame
        // tracks the content's fitting size, so any transient fit change
        // (mic glyph, editor rewrap, analysis start) resized the window and
        // made every row jump. The frame is user-owned; content adapts.
        .windowResizability(.automatic)
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            TextEditingCommands()
            
            CommandGroup(replacing: .newItem) {
                Button("New Translator Window") {
                    createNewTranslatorWindow()
                }
                .keyboardShortcut("n", modifiers: [.command])
            }
        }
        
        Window("Phrase Vault", id: "phrase_vault") {
            PhraseVaultView()
                .preferredColorScheme(.dark)
                .environmentObject(model)
                .frame(minWidth: 260, minHeight: 180)
        }
        .defaultSize(width: 480, height: 400)
        .windowResizability(.contentSize)
        .windowToolbarStyle(.unifiedCompact)
        
        // --- TV Display Teleprompter Scene ---
        Window("TV Display", id: "tv-display") {
            TVDisplayView()
                .toolbar(.hidden, for: .windowToolbar)
                .ignoresSafeArea()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1920, height: 1080)

        MenuBarExtra("Hjärna Talk", systemImage: captureTracker.isAnyCapturing ? "brain.head.profile.fill" : "brain") {
            let _ = windowObserver.trigger

            let mainWindows = AppDelegate.mainTranslatorWindows()

            if captureTracker.isAnyCapturing {
                Button("Stop Listening") {
                    NotificationCenter.default.post(name: Notification.Name("HTRemoteCommand"), object: "STOP_LISTENING")
                }
                Divider()
            }

            if mainWindows.count > 1 {
                Menu("Show HT Main") {
                    ForEach(Array(mainWindows.enumerated()), id: \.offset) { index, window in
                        Button("HT Main \(index + 1) (\(window.isVisible ? "Visible" : "Hidden"))") {
                            appDelegate.showSpecificMainWindow(window)
                        }
                        .help(window.title)

                        Button("Close HT Main \(index + 1)") {
                            appDelegate.closeSpecificMainWindow(window)
                        }
                    }
                }
            } else {
                Button("Show HT Main") {
                    appDelegate.showMainWindow()
                }
            }

            Button("Show Phrase Vault") {
                showOrCreatePhraseVault()
            }
            .help("Open or bring the single Phrase Vault window forward")

            Button("Show Teleprompter") {
                openWindow(id: "tv-display")
            }

            Button("New Translator Window") {
                createNewTranslatorWindow()
            }
            .keyboardShortcut("N")

            Divider()

            let visibleMainWindows = mainWindows.filter(\.isVisible)

            if visibleMainWindows.count == 1, let window = visibleMainWindows.first {
                Button("Copy Window Screenshot") {
                    appDelegate.copySpecificWindowScreenshotToClipboard(window)
                }
            } else if visibleMainWindows.count > 1 {
                Menu("Copy Window Screenshot") {
                    ForEach(Array(visibleMainWindows.enumerated()), id: \.offset) { _, window in
                        let title = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
                        Button(title) {
                            appDelegate.copySpecificWindowScreenshotToClipboard(window)
                        }
                    }
                }
            }

            Button("Copy Phrase Vault Screenshot") {
                copyPhraseVaultScreenshot()
            }
            .help("Open Phrase Vault if needed, then copy its window image to the clipboard")

            Divider()

            MenuBarShortcutsButton()

            Divider()

            Button("Build \(HTBuildInfo.shortLabel)") {}
                .disabled(true)
                .help(HTBuildInfo.fullLabel)

            Button("Copy Build Info") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(HTBuildInfo.fullLabel, forType: .string)
            }

            Button("Quit Hjärna Talk") {
                appDelegate.closeAllMainWindows()
                NSApp.terminate(nil)
            }
        }
    }

    private func showOrCreatePhraseVault() {
        if let window = AppDelegate.phraseVaultWindows().first {
            appDelegate.showPhraseVaultWindow(window)
            return
        }

        openWindow(id: "phrase_vault")
        let delegate = appDelegate
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak delegate] in
            guard let window = AppDelegate.phraseVaultWindows().first else { return }
            delegate?.showPhraseVaultWindow(window)
        }
    }

    private func copyPhraseVaultScreenshot() {
        guard let window = AppDelegate.phraseVaultWindows().first else {
            openWindow(id: "phrase_vault")
            let delegate = appDelegate
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak delegate] in
                guard let window = AppDelegate.phraseVaultWindows().first else { return }
                delegate?.showPhraseVaultWindow(window)
                delegate?.copySpecificWindowScreenshotToClipboard(window)
            }
            return
        }

        appDelegate.showPhraseVaultWindow(window)
        appDelegate.copySpecificWindowScreenshotToClipboard(window)
    }

    private func createNewTranslatorWindow() {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        print("[\(timestamp)] --- OPEN/CREATE TRIGGER: createNewTranslatorWindow() called ---")
        Thread.callStackSymbols.prefix(10).forEach { print("  \($0)") }
        openWindow(id: "main_window")
    }
    
}
