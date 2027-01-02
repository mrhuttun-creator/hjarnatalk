import AppKit
import SwiftUI

final class HotkeyReferenceWindowController {
    static let shared = HotkeyReferenceWindowController()
    private var window: NSWindow?

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let panel = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 780, height: 600),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        panel.title = "Keyboard Shortcuts"
        panel.contentView = NSHostingView(rootView: HotkeyReferenceView())
        panel.center()
        panel.setFrameAutosaveName("HotkeyReferenceWindow")
        panel.isReleasedWhenClosed = false
        window = panel
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Scope where a shortcut is active.
enum HotkeyScope: String, CaseIterable, Identifiable {
    case global = "Global"
    case htMain = "HT Main"
    case phraseVault = "Phrase Vault"
    case tvDisplay = "TV Display"

    var id: String { rawValue }

    var tint: Color {
        switch self {
        case .global: return .teal
        case .htMain: return .blue
        case .phraseVault: return .purple
        case .tvDisplay: return .orange
        }
    }
}

private struct HotkeyEntry: Identifiable {
    let id = UUID()
    let keys: String
    let scope: HotkeyScope
    let action: String
    var condition: String? = nil
}

private struct HotkeySection: Identifiable {
    let title: String
    let entries: [HotkeyEntry]
    var id: String { title }
}

/// Ordered by behaviour (what the key does), with a scope badge showing where
/// it works. Mirrors the active handlers in HTApp, GlobalInputManager,
/// ContentView, and PhraseVaultView.
private let hotkeySections: [HotkeySection] = [
    HotkeySection(title: "Capture & Microphone", entries: [
        HotkeyEntry(keys: "⌥§", scope: .global,
                    action: "Capture selected text into Area A",
                    condition: "Activates HT and focuses Area A if nothing is selected"),
        HotkeyEntry(keys: "⌥⌘§", scope: .global,
                    action: "Screen Region OCR into Area A (offline)",
                    condition: "Drag over a screen region; Esc or right-click cancels"),
        HotkeyEntry(keys: "⌘M", scope: .htMain,
                    action: "Toggle microphone dictation (Pronunciation Mirror)"),
        HotkeyEntry(keys: "⌘M", scope: .global,
                    action: "Toggle System Audio capture (inserts into Area A)",
                    condition: "Outside HT Main; stops the listening window or starts capture"),
        HotkeyEntry(keys: "⌥M", scope: .global,
                    action: "Toggle the active HT Main microphone",
                    condition: "Start when off, stop when on"),
        HotkeyEntry(keys: "⌘R", scope: .global,
                    action: "Start / stop timestamped YouTube spot capture",
                    condition: "Pill ON and no HT Main window key"),
        HotkeyEntry(keys: "⌘↩", scope: .global,
                    action: "Save captured phrase with its YouTube timestamp",
                    condition: "While a Save @ pill is pending")
    ]),
    HotkeySection(title: "Speech & Translation", entries: [
        HotkeyEntry(keys: "⌘A", scope: .htMain,
                    action: "Speak Area A",
                    condition: "Outside text boxes; remains Select All while editing"),
        HotkeyEntry(keys: "⌘B", scope: .htMain,
                    action: "Speak Area B"),
        HotkeyEntry(keys: "⌥A", scope: .global,
                    action: "Speak active HT Main Area A",
                    condition: "Works even while editing in Area A"),
        HotkeyEntry(keys: "⌥B", scope: .global,
                    action: "Speak active HT Main Area B",
                    condition: "Works even while editing in Area B"),
        HotkeyEntry(keys: "⌘⇧A", scope: .htMain,
                    action: "One-time manual OpenRouter translation of Area A into Area B")
    ]),
    HotkeySection(title: "HT Main Navigation & Editing", entries: [
        HotkeyEntry(keys: "↑ / ↓", scope: .htMain,
                    action: "Previous / next Area A phrase",
                    condition: "Follows the Phrase Vault playlist while a playback session feeds this window"),
        HotkeyEntry(keys: "↑ / ↓", scope: .htMain,
                    action: "Move through Explorer suggestions",
                    condition: "While the Hanzi Explorer is active"),
        HotkeyEntry(keys: "↩", scope: .htMain,
                    action: "Choose the selected Explorer result",
                    condition: "While the Hanzi or Russian Explorer is active"),
        HotkeyEntry(keys: "← / →", scope: .htMain,
                    action: "Step through Area C tokens in sync with Area A",
                    condition: "Chunk step mode"),
        HotkeyEntry(keys: "Esc", scope: .htMain,
                    action: "Exit chunk step mode",
                    condition: "Chunk step mode"),
        HotkeyEntry(keys: "⌘X", scope: .htMain,
                    action: "Clear all areas and notes (with confirmation)",
                    condition: "No text selection to cut"),
        HotkeyEntry(keys: "⌘P", scope: .htMain,
                    action: "Keep window on top / unpin"),
        HotkeyEntry(keys: "⌘N", scope: .global,
                    action: "New HT Main translator window")
    ]),
    HotkeySection(title: "Phrase Vault Selection & Playback", entries: [
        HotkeyEntry(keys: "↑ / ↓", scope: .phraseVault,
                    action: "Select previous / next phrase in the visible list and play it"),
        HotkeyEntry(keys: "← / →", scope: .phraseVault,
                    action: "Previous / next phrase in the active playback queue"),
        HotkeyEntry(keys: "1 / 2 / 3", scope: .phraseVault,
                    action: "Repeat phrase 1, 2, or 3 times",
                    condition: "When playback is stopped"),
        HotkeyEntry(keys: "P", scope: .phraseVault,
                    action: "Toggle Pimsleur mode",
                    condition: "When playback is stopped")
    ]),
    HotkeySection(title: "YouTube Playback Controls", entries: [
        HotkeyEntry(keys: "⌥← / ⌥→", scope: .global,
                    action: "Scrub Safari YouTube by −1 s / +1 s",
                    condition: "Also works in HT Main, Phrase Vault, and TV Display"),
        HotkeyEntry(keys: "⌥Space", scope: .global,
                    action: "Toggle YouTube Play / Pause (watch and Shorts)",
                    condition: "Also works in HT Main, Phrase Vault, and TV Display"),
        HotkeyEntry(keys: "Space", scope: .htMain,
                    action: "Toggle YouTube Play / Pause",
                    condition: "Outside text boxes; types normally while editing"),
        HotkeyEntry(keys: "Space", scope: .phraseVault,
                    action: "Toggle YouTube Play / Pause",
                    condition: "Outside text boxes; types normally while editing"),
        HotkeyEntry(keys: "Space", scope: .global,
                    action: "Play / Pause YouTube in Safari",
                    condition: "Native on watch pages; HT handles unfocused Shorts")
    ]),
    HotkeySection(title: "TV Display Teleprompter", entries: [
        HotkeyEntry(keys: "Space", scope: .tvDisplay,
                    action: "Play / pause playlist playback"),
        HotkeyEntry(keys: "← / →", scope: .tvDisplay,
                    action: "Previous / next phrase"),
        HotkeyEntry(keys: "1 / 2 / 3 · P", scope: .tvDisplay,
                    action: "Repeat count · toggle Pimsleur mode")
    ])
]

struct HotkeyReferenceView: View {
    @State private var selectedScope: HotkeyScope? = nil

    private var visibleSections: [HotkeySection] {
        hotkeySections.compactMap { section in
            let entries = section.entries.filter {
                selectedScope == nil || $0.scope == selectedScope
            }
            return entries.isEmpty ? nil : HotkeySection(title: section.title, entries: entries)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Keyboard Shortcuts")
                    .font(.title2.weight(.semibold))
                Spacer()
                Picker("Scope", selection: $selectedScope) {
                    Text("All Scopes").tag(nil as HotkeyScope?)
                    ForEach(HotkeyScope.allCases) { scope in
                        Text(scope.rawValue).tag(scope as HotkeyScope?)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 420)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(visibleSections) { section in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(section.title)
                                .font(.headline)
                                .foregroundStyle(Color.accentColor)

                            ForEach(section.entries) { entry in
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Text(entry.keys)
                                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(.primary)
                                        .frame(width: 92, alignment: .leading)
                                        .lineLimit(1)

                                    Text(entry.scope.rawValue)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(entry.scope.tint)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(
                                            Capsule().fill(entry.scope.tint.opacity(0.14))
                                        )
                                        .fixedSize()

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(entry.action)
                                            .font(.subheadline)
                                            .foregroundStyle(.primary)
                                        if let condition = entry.condition {
                                            Text(condition)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.vertical, 3)
                            }
                        }
                        .padding(.horizontal, 16)
                    }

                    Text("Global ⌥A / ⌥B / ⌥M consume macOS accent typing (å / ∫ / µ) while HT runs.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 16)
                        .padding(.top, 4)
                        .padding(.bottom, 10)
                }
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        .preferredColorScheme(.dark)
    }
}
