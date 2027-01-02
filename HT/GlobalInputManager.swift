import Cocoa
import Carbon
import ApplicationServices
import SwiftUI
import Combine

/// Unified input and event manager for Hjärna Talk
class GlobalInputManager: ObservableObject {
    static let shared = GlobalInputManager()

    private var hotKeyRef: EventHotKeyRef?
    private var optionCommandSectionHotKeyRef: EventHotKeyRef?
    private var systemAudioHotKeyRef: EventHotKeyRef?
    private var optionMHotKeyRef: EventHotKeyRef?
    private var speakAreaAHotKeyRef: EventHotKeyRef?
    private var speakAreaBHotKeyRef: EventHotKeyRef?
    private var safariOptionSpaceHotKeyRef: EventHotKeyRef?
    private var youtubeCommandRRef: EventHotKeyRef?
    private var youtubeCommandReturnRef: EventHotKeyRef?
    private var youtubeShortcutGlobalMonitor: Any?
    private var youtubeShortcutLocalMonitor: Any?

    /// Persisted state of the compact ⌘R pill in HT Main. The global ⌘R
    /// hotkey is registered only while this is ON and no HT Main window is key,
    /// so Safari/Finder/etc. keep their normal ⌘R unless the user opts in.
    @AppStorage("youtubeClipCommandREnabled") var isYouTubeCaptureHotKeyEnabled: Bool = false {
        didSet {
            objectWillChange.send()
            refreshCommandRHotKey()
        }
    }

    /// The single HT Main window that currently owns a pending YouTube clip
    /// save; global ⌘↩ is registered only for that window.
    @Published private(set) var pendingCommitWindowID: UUID?
    private var activeNotifications: [NSObjectProtocol] = []

    private enum HotKeyID {
        static let optionSection: UInt32 = 1001
        static let optionCommandSection: UInt32 = 1011
        static let commandM: UInt32 = 1002
        static let youtubeCommandR: UInt32 = 1003
        static let youtubeCommandReturn: UInt32 = 1006
        static let safariOptionSpace: UInt32 = 1007
        static let speakAreaA: UInt32 = 1008
        static let speakAreaB: UInt32 = 1009
        static let optionM: UInt32 = 1010
        static let signature: OSType = 0x48544C4B // "HTLK"
    }

    var onInputCaptured: ((String) -> Void)?
    var onActivateAndFocusAreaA: (() -> Void)?
    var onAccessibilityRequired: (() -> Void)?

    init() {
        installHotKeyHandler()
        rearmGlobalShortcuts()

        let center = NotificationCenter.default
        activeNotifications = [
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { self?.rearmGlobalShortcuts() }
            },
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.async {
                    self?.refreshSafariOptionSpaceHotKey()
                    self?.refreshCommandRHotKey()
                }
            },
            center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { self?.refreshSafariOptionSpaceHotKey() }
            },
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { self?.refreshCommandRHotKey() }
            },
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak self] _ in
                DispatchQueue.main.async { self?.refreshCommandRHotKey() }
            }
        ]
    }

    /// Idempotently (re-)registers Carbon hotkeys and YouTube key monitors.
    /// Re-arming on activation prevents a silent loss of ⌥§ / ⌥← / ⌥→ / ⌥Space
    /// until the user relaunches HT.
    private func rearmGlobalShortcuts() {
        setupHjarnaTalkHotkey()
        setupScreenRegionOCRHotkey()
        setupSystemAudioHotkey()
        setupOptionMHotKey()
        setupSpeakHotKeys()
        setupYouTubeShortcutMonitors()
        refreshSafariOptionSpaceHotKey()
        refreshCommandRHotKey()
    }

    /// ⌥A / ⌥B speak Area A / Area B from any app (including while editing in
    /// HT Main). Carbon hotkeys consume the key before native macOS typing, so
    /// ⌥A (`å`) and ⌥B (`∫`) are intentionally claimed while HT is running.
    private func setupSpeakHotKeys() {
        if let ref = speakAreaAHotKeyRef { UnregisterEventHotKey(ref); speakAreaAHotKeyRef = nil }
        if let ref = speakAreaBHotKeyRef { UnregisterEventHotKey(ref); speakAreaBHotKeyRef = nil }

        let aID = EventHotKeyID(signature: HotKeyID.signature, id: HotKeyID.speakAreaA)
        let aStatus = RegisterEventHotKey(0, UInt32(optionKey), aID, GetApplicationEventTarget(), 0, &speakAreaAHotKeyRef) // A
        if aStatus != noErr { print("HT: ⌥A speak hotkey registration failed with status \(aStatus)") }

        let bID = EventHotKeyID(signature: HotKeyID.signature, id: HotKeyID.speakAreaB)
        let bStatus = RegisterEventHotKey(11, UInt32(optionKey), bID, GetApplicationEventTarget(), 0, &speakAreaBHotKeyRef) // B
        if bStatus != noErr { print("HT: ⌥B speak hotkey registration failed with status \(bStatus)") }
    }

    private func handleSpeakHotKey(_ command: String) {
        Task { @MainActor in
            guard let windowID = preferredMainWindowID() else { return }
            NotificationCenter.default.post(
                name: Notification.Name("HTWindowCommand"),
                object: HTWindowCommand(command: command, targetWindowID: windowID)
            )
        }
    }

    /// ⌥M toggles the HT Main microphone from any app (start when off, stop
    /// when on), independent of ⌘M's outside-HT System Audio behavior.
    private func handleOptionMMicPress() {
        Task { @MainActor in
            guard let windowID = preferredMainWindowID() else { return }
            NotificationCenter.default.post(
                name: Notification.Name("HTWindowCommand"),
                object: HTWindowCommand(command: "TOGGLE_MIC", targetWindowID: windowID)
            )
        }
    }

    /// Prefers the key HT Main window when HT is active, otherwise the same
    /// active/capturing window used by HT's other global commands.
    private func preferredMainWindowID() -> UUID? {
        if NSApp.isActive,
           let window = NSApp.keyWindow,
           let targetID = HTWindowController.shared.modelID(for: window) {
            let title = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if title.hasPrefix("Hjärna Talk") || title == "HT" {
                return targetID
            }
        }
        return captureTargetWindowID()
    }

    /// ⌥Space in Safari is claimed as a Carbon hotkey rather than by the
    /// passive global key monitor: the monitor cannot consume the event, so
    /// YouTube's own Space handler would toggle first and HT's asynchronous
    /// AppleScript toggle would immediately undo it (~1 s later). Registering
    /// only while Safari is frontmost consumes the key before YouTube sees it
    /// and leaves ⌥Space untouched in other apps.
    private var isSafariFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.Safari"
            && !NSApp.isActive
    }

    func refreshSafariOptionSpaceHotKey() {
        let shouldRegister = isSafariFrontmost && safariOptionSpaceHotKeyRef == nil
        if shouldRegister {
            let hotKeyID = EventHotKeyID(signature: HotKeyID.signature, id: HotKeyID.safariOptionSpace)
            let status = RegisterEventHotKey(49, UInt32(optionKey), hotKeyID, GetApplicationEventTarget(), 0, &safariOptionSpaceHotKeyRef) // Space
            if status != noErr {
                print("HT: ⌥Space Safari hotkey registration failed with status \(status)")
                safariOptionSpaceHotKeyRef = nil
            }
        } else if !isSafariFrontmost, let ref = safariOptionSpaceHotKeyRef {
            UnregisterEventHotKey(ref)
            safariOptionSpaceHotKeyRef = nil
        }
    }

    private func handleSafariOptionSpacePress() {
        guard isSafariFrontmost else { return }
        enqueueYouTubePlaybackToggle()
    }

    deinit {
        activeNotifications.forEach { NotificationCenter.default.removeObserver($0) }
        unregisterClipHotKeys()
    }

    /// One handler for kEventHotKeyPressed dispatches by hotkey ID. Installing
    /// a separate handler per hotkey makes BOTH handlers fire for EVERY hotkey,
    /// so pressing Option+§ would also run the Cmd+M action (and vice versa).
    private func installHotKeyHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        InstallEventHandler(GetApplicationEventTarget(), { (_, event, _) -> OSStatus in
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr, hotKeyID.signature == HotKeyID.signature else { return noErr }
            switch hotKeyID.id {
            case HotKeyID.optionSection:
                GlobalInputManager.shared.handleOptionSectionPress()
            case HotKeyID.optionCommandSection:
                GlobalInputManager.shared.handleOptionCommandSectionPress()
            case HotKeyID.commandM:
                GlobalInputManager.shared.handleCommandMPress()
            case HotKeyID.youtubeCommandR:
                GlobalInputManager.shared.handleYouTubeCaptureToggle()
            case HotKeyID.youtubeCommandReturn:
                GlobalInputManager.shared.handleYouTubeCaptureCommit()
            case HotKeyID.safariOptionSpace:
                GlobalInputManager.shared.handleSafariOptionSpacePress()
            case HotKeyID.speakAreaA:
                GlobalInputManager.shared.handleSpeakHotKey("SPEAK_AREA_A")
            case HotKeyID.speakAreaB:
                GlobalInputManager.shared.handleSpeakHotKey("SPEAK_AREA_B")
            case HotKeyID.optionM:
                GlobalInputManager.shared.handleOptionMMicPress()
            default:
                break
            }
            return noErr
        }, 1, &eventType, nil, nil)
    }

    // MARK: - Global Hotkey (Option + §)
    private func setupHjarnaTalkHotkey() {
        if let existingRef = hotKeyRef {
            UnregisterEventHotKey(existingRef)
            hotKeyRef = nil
        }

        let sectionKeyCode: UInt32 = 10 // '§' ISO key code
        let optionModifier: UInt32 = UInt32(optionKey)
        let hotKeyID = EventHotKeyID(signature: HotKeyID.signature, id: HotKeyID.optionSection)

        let status = RegisterEventHotKey(sectionKeyCode, optionModifier, hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
        if status != noErr { print("HT: ⌥§ hotkey registration failed with status \(status)") }
    }

    // MARK: - Global Hotkey (Option + Command + §, Screen Region OCR)
    private func setupScreenRegionOCRHotkey() {
        if let existingRef = optionCommandSectionHotKeyRef {
            UnregisterEventHotKey(existingRef)
            optionCommandSectionHotKeyRef = nil
        }

        let sectionKeyCode: UInt32 = 10 // '§' ISO key code
        let modifiers: UInt32 = UInt32(optionKey | cmdKey)
        let hotKeyID = EventHotKeyID(signature: HotKeyID.signature, id: HotKeyID.optionCommandSection)

        let status = RegisterEventHotKey(sectionKeyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &optionCommandSectionHotKeyRef)
        if status != noErr { print("HT: ⌥⌘§ Screen Region OCR hotkey registration failed with status \(status)") }
    }

    private func handleOptionCommandSectionPress() {
        Task { @MainActor in
            ScreenRegionOCRService.shared.startSelection()
        }
    }

    // MARK: - Global Hotkey (Cmd + M)
    private func setupSystemAudioHotkey() {
        if let existingRef = systemAudioHotKeyRef {
            UnregisterEventHotKey(existingRef)
            systemAudioHotKeyRef = nil
        }

        let mKeyCode: UInt32 = 46 // 'M' (kVK_ANSI_M)
        let cmdModifier: UInt32 = UInt32(cmdKey)
        let hotKeyID = EventHotKeyID(signature: HotKeyID.signature, id: HotKeyID.commandM)

        let status = RegisterEventHotKey(mKeyCode, cmdModifier, hotKeyID, GetApplicationEventTarget(), 0, &systemAudioHotKeyRef)
        if status != noErr { print("HT: ⌘M hotkey registration failed with status \(status)") }
    }

    // MARK: - Global Hotkey (Option + M)
    private func setupOptionMHotKey() {
        if let ref = optionMHotKeyRef { UnregisterEventHotKey(ref); optionMHotKeyRef = nil }
        let hotKeyID = EventHotKeyID(signature: HotKeyID.signature, id: HotKeyID.optionM)
        let status = RegisterEventHotKey(46, UInt32(optionKey), hotKeyID, GetApplicationEventTarget(), 0, &optionMHotKeyRef) // M
        if status != noErr { print("HT: ⌥M mic hotkey registration failed with status \(status)") }
    }

    private func handleOptionSectionPress() {
        Task { @MainActor in
            switch await TextCaptureService.shared.captureText() {
            case .captured(let text):
                self.onInputCaptured?(text)
            case .noSelection:
                self.onActivateAndFocusAreaA?()
            case .accessibilityRequired:
                self.onAccessibilityRequired?()
            }
        }
    }

    private var isHTMainWindowKey: Bool {
        NSApp.keyWindow.map { window in
            let title = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return title.hasPrefix("Hjärna Talk") || title == "HT"
        } ?? false
    }

    private func handleCommandMPress() {
        Task { @MainActor in
            let controller = HTWindowController.shared
            let isMainKey = isHTMainWindowKey

            if isMainKey, let window = NSApp.keyWindow, let targetID = controller.modelID(for: window) {
                // Focused HT Main: toggle that window's microphone only.
                NotificationCenter.default.post(
                    name: Notification.Name("HTWindowCommand"),
                    object: HTWindowCommand(command: "TOGGLE_MIC", targetWindowID: targetID)
                )
                return
            }

            // Outside HT: stop whichever window is listening, or start system
            // audio in the active window (falling back to the first HT Main).
            let targetID = CaptureStateTracker.shared.capturingWindowIDs.first
                ?? WindowLinkState.shared.activeWindowID
                ?? NSApp.windows.compactMap { controller.modelID(for: $0) }.first
            guard let targetID else { return }
            NotificationCenter.default.post(
                name: Notification.Name("HTWindowCommand"),
                object: HTWindowCommand(command: "TOGGLE_GLOBAL_AUDIO", targetWindowID: targetID)
            )
        }
    }

    // MARK: - ⌘R YouTube Timestamp Capture

    /// Re-evaluates global ⌘R registration on pill changes and key-window changes.
    func refreshCommandRHotKey() {
        let shouldRegister = isYouTubeCaptureHotKeyEnabled && !isHTMainWindowKey
        if shouldRegister {
            guard youtubeCommandRRef == nil else { return }
            let hotKeyID = EventHotKeyID(signature: HotKeyID.signature, id: HotKeyID.youtubeCommandR)
            let status = RegisterEventHotKey(15, UInt32(cmdKey), hotKeyID, GetApplicationEventTarget(), 0, &youtubeCommandRRef) // R (kVK_ANSI_R)
            if status != noErr { print("HT: ⌘R hotkey registration failed with status \(status)") }
        } else if let ref = youtubeCommandRRef {
            UnregisterEventHotKey(ref)
            youtubeCommandRRef = nil
        }
    }

    /// ⌘↩ is only claimed while one HT Main has a pending timestamped clip.
    func setYouTubePendingCommitAvailable(_ available: Bool, windowID: UUID) {
        guard available || pendingCommitWindowID == windowID else { return }
        if available {
            pendingCommitWindowID = windowID
            guard youtubeCommandReturnRef == nil else { return }
            let hotKeyID = EventHotKeyID(signature: HotKeyID.signature, id: HotKeyID.youtubeCommandReturn)
            let status = RegisterEventHotKey(36, UInt32(cmdKey), hotKeyID, GetApplicationEventTarget(), 0, &youtubeCommandReturnRef) // Return (kVK_Return)
            if status != noErr { print("HT: ⌘↩ hotkey registration failed with status \(status)") }
        } else {
            pendingCommitWindowID = nil
            if let ref = youtubeCommandReturnRef {
                UnregisterEventHotKey(ref)
                youtubeCommandReturnRef = nil
            }
        }
    }

    func unregisterClipHotKeys() {
        pendingCommitWindowID = nil
        if let ref = optionCommandSectionHotKeyRef {
            UnregisterEventHotKey(ref)
            optionCommandSectionHotKeyRef = nil
        }
        if let ref = optionMHotKeyRef {
            UnregisterEventHotKey(ref)
            optionMHotKeyRef = nil
        }
        if let ref = safariOptionSpaceHotKeyRef {
            UnregisterEventHotKey(ref)
            safariOptionSpaceHotKeyRef = nil
        }
        if let ref = speakAreaAHotKeyRef {
            UnregisterEventHotKey(ref)
            speakAreaAHotKeyRef = nil
        }
        if let ref = speakAreaBHotKeyRef {
            UnregisterEventHotKey(ref)
            speakAreaBHotKeyRef = nil
        }
        if let ref = youtubeCommandRRef {
            UnregisterEventHotKey(ref)
            youtubeCommandRRef = nil
        }
        if let ref = youtubeCommandReturnRef {
            UnregisterEventHotKey(ref)
            youtubeCommandReturnRef = nil
        }
        if let monitor = youtubeShortcutGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            youtubeShortcutGlobalMonitor = nil
        }
        if let monitor = youtubeShortcutLocalMonitor {
            NSEvent.removeMonitor(monitor)
            youtubeShortcutLocalMonitor = nil
        }
    }

    // MARK: - ⌥← / ⌥→ / ⌥Space Universal YouTube controls (+ Space in HT / Shorts)

    /// Single owner for YouTube keyboard shortcuts. The local monitor handles
    /// HT windows (consuming the key before native text/arrow handling), and the
    /// global monitor handles Safari when it is frontmost.
    private func setupYouTubeShortcutMonitors() {
        if let monitor = youtubeShortcutGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            youtubeShortcutGlobalMonitor = nil
        }
        if let monitor = youtubeShortcutLocalMonitor {
            NSEvent.removeMonitor(monitor)
            youtubeShortcutLocalMonitor = nil
        }

        youtubeShortcutGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleGlobalYouTubeShortcut(event)
        }
        youtubeShortcutLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleLocalYouTubeShortcut(event) ? nil : event
        }
    }

    /// Handles ⌥←/⌥→ (±1 s) and ⌥Space (play/pause) while Safari is frontmost.
    /// Plain Space is left to YouTube natively except on Shorts where the
    /// unfocused-video case needs HT's help.
    private func handleGlobalYouTubeShortcut(_ event: NSEvent) {
        guard let front = NSWorkspace.shared.frontmostApplication,
              front.bundleIdentifier == "com.apple.Safari" else { return }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.intersection([.command, .control, .shift]).isEmpty else { return }
        let key = event.keyCode

        if flags.contains(.option) {
            // Only ⌥←/⌥→ here; ⌥Space is claimed as a consuming Carbon
            // hotkey while Safari is frontmost so YouTube cannot toggle twice.
            if key == 123 || key == 124 { performYouTubeShortcut(key: key) }
            return
        }

        // Plain Space on Safari /shorts/ when the video hasn't been clicked.
        guard key == 49, !safariChromeIsEditingText() else { return }
        enqueueYouTubePlaybackToggle(shortsOnly: true)
    }

    /// Handles all Option YouTube shortcuts in HT windows regardless of text
    /// focus (including Area A editing), plus plain Space outside text boxes.
    private func handleLocalYouTubeShortcut(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.intersection([.command, .control, .shift]).isEmpty else { return false }
        let key = event.keyCode
        let hasOption = flags.contains(.option)
        guard key == 123 || key == 124 || key == 49 else { return false }
        if (key == 123 || key == 124) && !hasOption { return false }

        guard let window = event.window ?? NSApp.keyWindow else { return false }
        let title = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let isHTMain = title.hasPrefix("Hjärna Talk") || title == "HT"
        let isPhraseVault = title.hasPrefix("Phrase Vault")
        let isTVDisplay = title == "TV Display"
        guard isHTMain || isPhraseVault || isTVDisplay else { return false }

        if hasOption {
            // ⌥← / ⌥→ / ⌥Space always control YouTube inside HT windows.
            performYouTubeShortcut(key: key)
            return true
        }

        // Plain Space keeps normal typing in editors; outside editors HT Main
        // and Phrase Vault toggle YouTube (TV Display uses it for playlist).
        guard key == 49, isHTMain || isPhraseVault else { return false }
        if let responder = window.firstResponder {
            if let textView = responder as? NSTextView, textView.isEditable { return false }
            if let field = responder as? NSTextField, field.isEditable { return false }
        }
        performYouTubeShortcut(key: 49)
        return true
    }

    /// Serializes play/pause AppleScript calls so rapid ⌥Space presses cannot
    /// overlap and leave Safari's YouTube player buffering/jammed.
    private var youtubeToggleChain: Task<Void, Never>?

    private func enqueueYouTubePlaybackToggle(shortsOnly: Bool = false) {
        let previous = youtubeToggleChain
        youtubeToggleChain = Task { @MainActor in
            await previous?.value
            _ = try? await SafariYouTubeTimestampService().togglePlayPause(shortsOnly: shortsOnly)
        }
    }

    private func performYouTubeShortcut(key: UInt16) {
        switch key {
        case 123, 124:
            let delta: Double = key == 123 ? -1 : 1
            Task { @MainActor in
                guard let result = try? await SafariYouTubeTimestampService().nudgeYouTubeTime(by: delta) else { return }
                let seconds = max(0, Int(result.currentTime.rounded(.down)))
                NotificationCenter.default.post(
                    name: Notification.Name("HTYouTubeTimeNudged"),
                    object: nil,
                    userInfo: ["seconds": seconds, "duration": result.duration as Any]
                )
            }
        case 49:
            enqueueYouTubePlaybackToggle()
        default:
            break
        }
    }

    /// Best-effort: detects when Safari's own focused UI element is a text input
    /// (address/search/find field) so we don't hijack Space meant for typing.
    private func safariChromeIsEditingText() -> Bool {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").first else { return false }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let focused else { return false }
        let el = focused as! AXUIElement
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXRoleAttribute as CFString, &role)
        let r = (role as? String) ?? ""
        if ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(r) { return true }
        var subrole: CFTypeRef?
        AXUIElementCopyAttributeValue(el, kAXSubroleAttribute as CFString, &subrole)
        let sr = (subrole as? String) ?? ""
        if sr.contains("SearchField") || sr.contains("TextField") { return true }
        return false
    }

    private func captureTargetWindowID() -> UUID? {
        CaptureStateTracker.shared.capturingWindowIDs.first
            ?? WindowLinkState.shared.activeWindowID
            ?? NSApp.windows.compactMap { HTWindowController.shared.modelID(for: $0) }.first
    }

    private func handleYouTubeCaptureToggle() {
        guard isYouTubeCaptureHotKeyEnabled, !isHTMainWindowKey else { return }
        Task { @MainActor in
            guard let windowID = captureTargetWindowID() else { return }
            NotificationCenter.default.post(
                name: Notification.Name("HTWindowCommand"),
                object: HTWindowCommand(command: "TOGGLE_YOUTUBE_CLIP", targetWindowID: windowID)
            )
        }
    }

    private func handleYouTubeCaptureCommit() {
        guard let windowID = pendingCommitWindowID else { return }
        NotificationCenter.default.post(
            name: Notification.Name("HTWindowCommand"),
            object: HTWindowCommand(command: "COMMIT_YOUTUBE_CLIP", targetWindowID: windowID)
        )
    }
}
