import AppKit
import ApplicationServices
import Carbon

enum TextCaptureOutcome {
    case captured(String)
    case noSelection
    case accessibilityRequired
}

@MainActor
final class TextCaptureService {
    static let shared = TextCaptureService()
    private init() {}

    /// Lightweight on-disk diagnostics (the unified log is not reliably
    /// readable for this process). Appends one short line per capture step.
    private func logCapture(_ message: String) {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/HT", isDirectory: true)
        let url = dir.appendingPathComponent("capture.log")
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url, options: .atomic)
        }
    }

    func captureText() async -> TextCaptureOutcome {
        // Reading another app's selection and posting a synthetic Cmd+C both
        // depend on Accessibility access. Report that state explicitly instead
        // of returning an empty string that looks like "nothing selected".
        guard AXIsProcessTrusted() else { return .accessibilityRequired }

        // Read the selection before bringing HT forward. This also allows the
        // hotkey to capture text selected inside HT's own Hanzi Explorer.
        guard let frontmost = NSWorkspace.shared.frontmostApplication else {
            return .noSelection
        }
        let frontName = frontmost.localizedName ?? frontmost.bundleIdentifier ?? "?"
        logCapture("press frontmost=\(frontName) pid=\(frontmost.processIdentifier)")

        // 1. Fast AX check on the focused element only (native controls).
        //    Descendant searches across web/Electron AX trees are slow over
        //    IPC and were removed; browsers are covered by the copy fallback.
        if let text = captureAXSelection(for: frontmost),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            logCapture("captured \(text.count) chars via AX from \(frontName)")
            return .captured(text)
        }
        logCapture("AX miss in \(frontName)")

        // Inside HT itself there is no cross-app selection to copy; the AX
        // check above already covered HT's text views. Bail immediately
        // instead of posting a synthetic copy to ourselves.
        if frontmost.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            logCapture("frontmost is HT itself; no clipboard fallback")
            return .noSelection
        }

        // 2. Fallback: copy while the original app still has focus.
        if let text = await captureClipboardFallback(),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            logCapture("captured \(text.count) chars via clipboard from \(frontName)")
            return .captured(text)
        }

        logCapture("no selection found in \(frontName)")
        return .noSelection
    }

    private func captureAXSelection(for app: NSRunningApplication) -> String? {
        let appAX = AXUIElementCreateApplication(app.processIdentifier)
        var focused: CFTypeRef?

        let focusedStatus = AXUIElementCopyAttributeValue(appAX, kAXFocusedUIElementAttribute as CFString, &focused)
        guard focusedStatus == .success, let element = focused else {
            logCapture("AX focused element failed err=\(focusedStatus.rawValue)")
            return nil
        }

        let axElement = element as! AXUIElement
        var selectedValue: CFTypeRef?
        let selectedStatus = AXUIElementCopyAttributeValue(axElement, kAXSelectedTextAttribute as CFString, &selectedValue)
        if selectedStatus == .success, let selected = selectedValue as? String, !selected.isEmpty {
            return selected
        }
        logCapture("AX selectedText err=\(selectedStatus.rawValue)")

        var rangeValue: CFTypeRef?
        if AXUIElementCopyAttributeValue(axElement, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
           let range = rangeValue {
            var stringValue: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(
                axElement, kAXStringForRangeParameterizedAttribute as CFString, range, &stringValue
            ) == .success, let string = stringValue as? String, !string.isEmpty {
                return string
            }
        }
        return nil
    }

    private func postCommandC(tap: CGEventTapLocation) {
        guard let src = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: true),
              let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_C), keyDown: false) else {
            logCapture("could not create ⌘C events")
            return
        }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: tap)
        up.post(tap: tap)
    }

    private func pollClipboard(changeCount oldChangeCount: Int) async -> String? {
        let pb = NSPasteboard.general
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(25))
            if pb.changeCount != oldChangeCount, let text = pb.string(forType: .string) {
                return text
            }
        }
        return nil
    }

    private func captureClipboardFallback() async -> String? {
        let pb = NSPasteboard.general

        // Session tap first: on current macOS the HID tap's synthetic ⌘C is
        // ignored by other apps, while the session tap is delivered (verified
        // in capture.log, 2027-01-01). HID tap remains as a fallback.
        var oldChangeCount = pb.changeCount
        postCommandC(tap: .cgSessionEventTap)
        if let text = await pollClipboard(changeCount: oldChangeCount) { return text }
        logCapture("session-tap ⌘C no clipboard change (\(oldChangeCount) → \(pb.changeCount))")

        oldChangeCount = pb.changeCount
        postCommandC(tap: .cghidEventTap)
        if let text = await pollClipboard(changeCount: oldChangeCount) { return text }
        logCapture("clipboard unchanged after ⌘C attempts (\(oldChangeCount) → \(pb.changeCount))")
        return nil
    }
}
