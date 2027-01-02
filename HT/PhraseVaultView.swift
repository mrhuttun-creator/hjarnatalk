import SwiftUI
import AVFoundation
import AppKit

private struct PhraseVaultWindowTitle: NSViewRepresentable {
    let phraseCount: Int

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        updateTitle(for: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        updateTitle(for: nsView)
    }

    private func updateTitle(for view: NSView) {
        let title = "Phrase Vault (\(phraseCount))"
        DispatchQueue.main.async {
            guard let window = view.window, window.title != title else { return }
            window.title = title
        }
    }
}

struct PlaybackTranslationOption: Identifiable {
    let code: String
    let title: String
    var id: String { code }
}

/// Shared by playback setup, the global PV row setting, and each row's override.
let pvTranslationOptions: [PlaybackTranslationOption] = [
    PlaybackTranslationOption(code: "areaB", title: "Area B"),
    PlaybackTranslationOption(code: "en", title: "English"),
    PlaybackTranslationOption(code: "fi", title: "Finnish"),
    PlaybackTranslationOption(code: "ru", title: "Russian"),
    PlaybackTranslationOption(code: "zh", title: "Chinese")
]

func pvTranslationTitle(_ code: String) -> String {
    pvTranslationOptions.first(where: { $0.code == code })?.title ?? code.uppercased()
}

/// Multiplies scroll-wheel deltas inside Phrase Vault windows so a large
/// vault can be browsed faster. One local monitor is installed while any PV
/// window is visible; other windows and apps are untouched.
private final class PVScrollAccelerator {
    static let shared = PVScrollAccelerator()

    private var monitor: Any?
    private var pendingX: Double = 0
    private var pendingY: Double = 0

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            guard let window = event.window, window.title.hasPrefix("Phrase Vault"),
                  event.type == .scrollWheel else { return event }
            let speed = PhraseStore.shared.scrollSpeed
            guard speed > 1.001, let cgEvent = event.cgEvent, let copy = cgEvent.copy() else {
                self.pendingX = 0
                self.pendingY = 0
                return event
            }
            if event.hasPreciseScrollingDeltas {
                let y = event.scrollingDeltaY * speed + self.pendingY
                let x = event.scrollingDeltaX * speed + self.pendingX
                let roundedY = Int64(y.rounded(.towardZero))
                let roundedX = Int64(x.rounded(.towardZero))
                self.pendingY = y - Double(roundedY)
                self.pendingX = x - Double(roundedX)
                // Coarse delta first (setting it also rewrites point deltas),
                // then the exact point delta for precise trackpad scrolling.
                copy.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: roundedY / 8)
                copy.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: roundedX / 8)
                copy.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: roundedY)
                copy.setIntegerValueField(.scrollWheelEventPointDeltaAxis2, value: roundedX)
            } else {
                let y = Double(event.deltaY) * speed + self.pendingY
                let x = Double(event.deltaX) * speed + self.pendingX
                let roundedY = Int64(y.rounded(.towardZero))
                let roundedX = Int64(x.rounded(.towardZero))
                self.pendingY = y - Double(roundedY)
                self.pendingX = x - Double(roundedX)
                copy.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: roundedY)
                copy.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: roundedX)
            }
            return NSEvent(cgEvent: copy) ?? event
        }
    }

    func uninstall() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        pendingX = 0
        pendingY = 0
    }
}

struct PhraseVaultView: View {
    private enum PlaylistPromptMode: Equatable {
        case create
        case rename
        case recap
    }

    @ObservedObject private var store = PhraseStore.shared
    @ObservedObject private var mediaEnvironment = MediaEnvironmentCoordinator.shared
    @EnvironmentObject var model: HTModel
    @Environment(\.openWindow) private var openWindow
    @State private var showingNewPlaylistAlert = false
    @State private var phrasePendingDeletion: SavedPhrase? = nil
    @State private var isShowingMergeConfirmation = false
    @State private var mergeFeedbackMessage: String?
    @State private var showOpenRouterKeyEntry = false
    @State private var openRouterKeyInput = ""
    @State private var openRouterKeySaveFailed = false
    @State private var playlistPromptMode: PlaylistPromptMode = .create
    @State private var showingMarantzOutputError = false
    @State private var marantzOutputError = ""
    @State private var isConnectingMarantz = false
    @State private var newPlaylistName = ""
    @State private var recapCommand = "Recap 7 days"
    @State private var recapCommandError: String?
    @State private var playlistIDBeingRenamed: UUID? = nil
    @State private var isPlaylistPlaying = false
    @State private var isPlaylistPaused = false
    @State private var playlistTask: Task<Void, Never>? = nil
    @State private var playlistRunID = UUID()
    @State private var currentPlaylistIndex = 0
    /// Single list selection shared by mouse clicks and Up/Down arrows.
    @State private var selectedPhraseID: SavedPhrase.ID?
    @State private var isSearchPlayback = false
    @State private var searchPlaybackPhrases: [SavedPhrase] = []
    @State private var isPimsleurEnabled = false
    @State private var isCustomBreakdownEnabled = false
    @State private var phraseRepeatCount = 3
    @State private var showingPlaylistOnly = true
    @State private var showingPhraseDates = false
    @State private var showingPhraseNumbers = false
    @State private var scrollSpeed: Double = 1.0
    @State private var showScrollSpeedPopover = false
    @State private var showingPlaylistManager = false
    @State private var searchText = ""
    @State private var searchMode: VaultSearchMode = .text
    @State private var showingRadicalPicker = false
    @State private var soundSearchIncludesOtherTones = false
    @State private var soundSearchHomophones: Set<String> = []
    @State private var soundSearchExpansionTask: Task<Void, Never>? = nil
    @State private var evaluationContext: NaturalnessEvaluationContext? = nil
    @State private var showingEvaluationHistory = false
    /// Single source of truth is the store value (also bound by HT Main's
    /// settings menu); this is a read-through lens so the two menus can
    /// never drift apart. Mutations go through
    /// `store.setPlaybackTranslationLanguages` (see the toggle below).
    private var selectedPlaybackTranslationLanguages: [String] {
        store.playbackTranslationLanguages
    }
    @State private var playbackTranslationCache: [String: String] = [:]
    
    private var playbackTranslationOptions: [PlaybackTranslationOption] { pvTranslationOptions }
    
    @State private var isTranslationBeforeEnabled = false
    @State private var isTranslationAfterEnabled = false
    
    enum VoiceMode: String, CaseIterable, Identifiable {
        case selected = "Selected"
        case random = "Random"
        var id: String { rawValue }
    }
    
    @State private var voiceMode: VoiceMode = .selected
    @State private var lastRandomizedChineseVoiceIdentifier: String? = nil

    private var unevaluatedPhrases: [SavedPhrase] {
        store.phrases.filter { $0.naturalnessBadge == nil }
    }

    private var deletePhraseConfirmationMessage: String {
        guard let phrase = phrasePendingDeletion else { return "" }
        let sourceText = phrase.hanzi
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let translation = phrase.translation
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let previewLimit = 120
        let preview = String(sourceText.prefix(previewLimit))
        let truncatedPreview = sourceText.count > previewLimit ? preview + "…" : preview
        let phraseDescription = translation.isEmpty || translation == sourceText
            ? truncatedPreview
            : "\(truncatedPreview)\n\(String(translation.prefix(80)))"

        return "\(phraseDescription)\n\nThis removes the saved phrase from every playlist."
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Toggle("Before", isOn: $isTranslationBeforeEnabled)
                    .toggleStyle(.button)
                    .disabled(isPlaylistPlaying)
                Toggle("After", isOn: $isTranslationAfterEnabled)
                    .toggleStyle(.button)
                    .disabled(isPlaylistPlaying)
                
                Picker("Phrase repeats", selection: $phraseRepeatCount) {
                    ForEach(1...10, id: \.self) { count in
                        Text("\(count)").tag(count)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 58)
                .disabled(isPlaylistPlaying)
                .help("Number of full-phrase presentations (1–10)")
                
                Toggle("Pimsleur", isOn: $isPimsleurEnabled)
                    .toggleStyle(.button)
                    .help("Enable reverse-build playback")
                    .disabled(isPlaylistPlaying)
                Toggle("Breakdown", isOn: $isCustomBreakdownEnabled)
                    .toggleStyle(.button)
                    .help("Play saved phrase breakdowns with their custom pauses")
                    .disabled(isPlaylistPlaying)

                Toggle("", isOn: Binding(
                    get: { voiceMode == .random },
                    set: { voiceMode = $0 ? .random : .selected }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(isPlaylistPlaying)
                .help("Randomize the Chinese voice for each spoken segment; off uses the HT Main selection")

                // 1. Independent Marantz Power & Route Button (Great for night listening)
                Button {
                    Task {
                        await connectToMarantz()
                    }
                } label: {
                    Label(isConnectingMarantz ? "Connecting CINEMA 70s…" : "Marantz", systemImage: "power.circle")
                        .font(.caption)
                        .lineLimit(1)
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .disabled(isConnectingMarantz)
                .help("Wake the Marantz and route Hjärna Talk audio to it independently")
                .alert("Marantz CINEMA 70s AirPlay", isPresented: $showingMarantzOutputError) {
                    Button("OK", role: .cancel) { }
                } message: {
                    Text(marantzOutputError)
                }

                // TV power and mirroring are a deliberate, state-aware choice.
                Menu {
                    Button {
                        openWindow(id: "tv-display")
                        Task {
                            await mediaEnvironment.launchTV(turnTVOn: true)
                        }
                    } label: {
                        Label("TV is off: turn on, then mirror", systemImage: "power")
                    }

                    Button {
                        openWindow(id: "tv-display")
                        Task {
                            await mediaEnvironment.launchTV(turnTVOn: false)
                        }
                    } label: {
                        Label("TV is already on: mirror only", systemImage: "tv")
                    }
                } label: {
                    Label("Launch TV", systemImage: "tv.badge.wi.fi")
                        .font(.caption)
                        .lineLimit(1)
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .pointingHandCursor()
                .disabled(mediaEnvironment.isLaunching)
                .help("Choose whether to toggle TV power before opening the teleprompter and starting Panasonic mirroring. Audio output stays unchanged.")
                .alert("Panasonic TV", isPresented: $mediaEnvironment.showingError) {
                    Button("OK", role: .cancel) { }
                } message: {
                    Text(mediaEnvironment.launchError ?? "HT couldn't start Panasonic mirroring.")
                }

                Divider().frame(height: 18)
                
                Button {
                    openWindow(id: "tv-display")
                } label: {
                    Image(systemName: "tv")
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help("Open TV Teleprompter Window")

            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            
            HStack(spacing: 8) {
                Menu {
                    if store.playlists.isEmpty {
                        Text("No playlists created").foregroundStyle(.secondary)
                    } else {
                        ForEach(store.playlists) { playlist in
                            Button {
                                store.activePlaylistID = playlist.id
                                currentPlaylistIndex = 0
                                stopPlaylistPlayback()
                            } label: {
                                HStack {
                                    Text(verbatim: playlistDisplayName(playlist))
                                    if store.activePlaylistID == playlist.id { Image(systemName: "checkmark") }
                                }
                            }
                        }
                    }
                    Divider()
                    Button("New Playlist...") {
                        playlistPromptMode = .create
                        newPlaylistName = ""
                        playlistIDBeingRenamed = nil
                        showingNewPlaylistAlert = true
                    }
                    Button("Recap...") {
                        playlistPromptMode = .recap
                        recapCommand = "Recap 7 days"
                        recapCommandError = nil
                        showingNewPlaylistAlert = true
                    }
                    if let activeID = store.activePlaylistID {
                        Divider()
                        Button("Rename Active Playlist...") {
                            playlistPromptMode = .rename
                            playlistIDBeingRenamed = activeID
                            newPlaylistName = store.activePlaylist?.name ?? ""
                            showingNewPlaylistAlert = true
                        }
                        Button(role: .destructive) {
                            store.deletePlaylist(id: activeID)
                            currentPlaylistIndex = 0
                            stopPlaylistPlayback()
                        } label: {
                            Label("Delete Active Playlist", systemImage: "trash")
                        }
                    }
                } label: {
                    Label(
                        title: { Text(verbatim: store.activePlaylist.map(playlistDisplayName) ?? "Select Playlist") },
                        icon: { Image(systemName: "folder.fill") }
                    )
                    .font(.subheadline)
                }
                .menuStyle(.borderlessButton)
                
                Button {
                    showingPlaylistManager = true
                } label: {
                    Image(systemName: "arrow.up.arrow.down.circle")
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help("Manage Playlists")
                .popover(isPresented: $showingPlaylistManager) {
                    PlaylistManagerView()
                }
                
                Picker("", selection: $showingPlaylistOnly) {
                    Text("Playlist").tag(true)
                    Text("All Phrases").tag(false)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 220)

                Spacer()

                Toggle("Show Phrase Dates", isOn: $showingPhraseDates)
                    .toggleStyle(.checkbox)
                    .font(.subheadline)
                    .help("Show or hide compact save dates beside each phrase")

                Toggle("Show #", isOn: $showingPhraseNumbers)
                    .toggleStyle(.checkbox)
                    .font(.subheadline)
                    .help("Show each phrase's position in All Phrases, including in playlists. This is the number used by the Picked badge.")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField(searchMode == .sound
                          ? "Sound search — type a character"
                          : "Search all phrases", text: $searchText)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .help(searchMode == .sound
                          ? "Type a Chinese character to find every phrase containing its homophones (same sound, same tone). Search doesn't change playlist order or playback."
                          : "Search every saved phrase by Chinese, pinyin, translation, notes, or a single character's radical. Search doesn't change playlist order or playback.")
                    .onChange(of: searchText) { _, _ in updateSoundSearchExpansion() }
                Button {
                    showingRadicalPicker = true
                } label: {
                    Image(systemName: "character.book.closed")
                        .frame(width: 18, alignment: .center)
                        .padding(4)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help("Browse radicals and components used in your saved phrases")
                .popover(isPresented: $showingRadicalPicker, arrowEdge: .bottom) {
                    VaultRadicalPickerView(phrases: store.phrases) { glyph in
                        searchMode = .text
                        searchText = glyph
                        showingRadicalPicker = false
                    }
                }

                Picker("", selection: $searchMode) {
                    Text("Text").tag(VaultSearchMode.text)
                    Text("Sound").tag(VaultSearchMode.sound)
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 110)
                .help("Text: match Chinese, pinyin, translation, notes or radicals. Sound: match phrases containing homophones of the typed character.")
                .onChange(of: searchMode) { _, _ in updateSoundSearchExpansion() }
                if searchMode == .sound {
                    Toggle("Other tones", isOn: $soundSearchIncludesOtherTones)
                        .toggleStyle(.checkbox)
                        .font(.subheadline)
                        .help("Also include characters with the same syllable but a different tone (是 shì → also 十 shí, 时 shí)")
                        .onChange(of: soundSearchIncludesOtherTones) { _, _ in updateSoundSearchExpansion() }
                }
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear search")

                    Button { toggleSearchPlayback() } label: {
                        HStack(spacing: 3) {
                            Image(systemName: isPlaylistPlaying && isSearchPlayback ? "pause.fill" : "play.fill")
                            Text(searchPlaybackButtonTitle)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .disabled(searchResultPhrases.isEmpty && !isSearchPlayback)
                    .help("Play all search results in order, using the current Before/After, repeat, Pimsleur and Breakdown settings")
                }
                if !unevaluatedPhrases.isEmpty {
                    Button {
                        let batch = Array(unevaluatedPhrases.prefix(NaturalnessEvaluationSheet.batchSize))
                        evaluationContext = .batch(batch)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "sparkles")
                            Text("\(unevaluatedPhrases.count) unchecked")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Ask Google about Chinese naturalness — first \(min(unevaluatedPhrases.count, NaturalnessEvaluationSheet.batchSize)) unchecked phrases")
                }
                Button { showingEvaluationHistory = true } label: {
                    Image(systemName: "clock.arrow.circlepath")
                        .padding(2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help("Evaluation history — what you asked Google, its answer and the similar phrases it suggested")

                if store.duplicatePhraseRemovableCount > 0 {
                    Button { isShowingMergeConfirmation = true } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.triangle.merge")
                            Text("Merge \(store.duplicatePhraseRemovableCount) duplicates")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help("Merge phrases saved twice under different target languages (backup first)")
                }

                if let mergeFeedbackMessage {
                    Text(mergeFeedbackMessage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(7)
            .background {
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.secondary.opacity(0.10))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .stroke(Color.secondary.opacity(0.18), lineWidth: 1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            
            Divider()
            
            VaultListView(
                isPlaylistPlaying: isPlaylistPlaying,
                selectedPhraseID: $selectedPhraseID,
                showingPlaylistOnly: $showingPlaylistOnly,
                searchText: $searchText,
                searchMode: searchMode,
                soundSearchHomophones: soundSearchHomophones,
                showingPhraseDates: showingPhraseDates,
                showingPhraseNumbers: showingPhraseNumbers,
                onRequestDelete: { phrasePendingDeletion = $0 },
                onRequestEvaluate: { evaluationContext = .single($0) }
            )
        }
        .frame(minWidth: 320, minHeight: 200)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                // Single setup pulldown in the window top bar: configuration
                // lives here, operational rows stay clean. Font sizes stay
                // in HT Main's AA popover (per-window display setting).
                Menu {
                    Section("Playback translation languages") {
                        ForEach(playbackTranslationOptions) { option in
                            let order = selectedPlaybackTranslationLanguages.firstIndex(of: option.code)
                            Button {
                                togglePlaybackTranslationLanguage(option.code)
                            } label: {
                                let mark = order == nil ? "☐" : "☑"
                                let number = order.map { " \($0 + 1)." } ?? ""
                                Text("\(mark)\(number) \(option.title)")
                            }
                            .disabled(isPlaylistPlaying)
                        }
                    }

                    Section("Row translation language") {
                        ForEach(playbackTranslationOptions) { option in
                            Button {
                                store.setRowTranslationLanguage(option.code)
                            } label: {
                                let mark = store.rowTranslationLanguage == option.code ? "☑" : "☐"
                                Text("\(mark) \(option.title)")
                            }
                        }
                    }

                    Divider()

                    Button {
                        openRouterKeySaveFailed = false
                        showOpenRouterKeyEntry = true
                    } label: {
                        Label("OpenRouter API key…", systemImage: "key.fill")
                    }
                } label: {
                    Image(systemName: "gearshape")
                }
                .menuStyle(.borderlessButton)
                .help("Settings — playback languages, displayed row translation language and OpenRouter key")
                .popover(isPresented: $showOpenRouterKeyEntry) {
                    openRouterKeyEntryView
                }

                Button {
                    showScrollSpeedPopover.toggle()
                } label: {
                    Image(systemName: "arrow.up.arrow.down.circle")
                }
                .help("Phrase Vault scroll speed")
                .accessibilityLabel("Phrase Vault scroll speed")
                .popover(isPresented: $showScrollSpeedPopover) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Scroll speed")
                            Spacer()
                            Text(String(format: "%.2f×", scrollSpeed))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: $scrollSpeed, in: 1...5, step: 0.25)
                            .frame(width: 180)
                        Text("Multiplies trackpad and mouse-wheel scrolling in Phrase Vault.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .frame(width: 180, alignment: .leading)
                    }
                    .padding(12)
                }

                Button { stepPlaylist(direction: -1) } label: {
                    Image(systemName: "backward.fill")
                }
                .help("Previous phrase")
                .accessibilityLabel("Previous phrase")
                .disabled(!hasPlayableQueue)

                Button { stopPlaylistPlayback() } label: {
                    Image(systemName: "stop.circle.fill")
                        .foregroundStyle(.red)
                }
                .help("Stop playback")
                .accessibilityLabel("Stop playback")
                .disabled(!isPlaylistPlaying && !isPlaylistPaused)

                Button { togglePlaylistPlayback() } label: {
                    Image(systemName: isPlaylistPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .foregroundStyle(isPlaylistPlaying ? .orange : .accentColor)
                }
                .help(isPlaylistPlaying ? "Pause playback" : "Play playlist")
                .accessibilityLabel(isPlaylistPlaying ? "Pause playback" : "Play playlist")
                .disabled(!hasPlayableQueue)

                Button { stepPlaylist(direction: 1) } label: {
                    Image(systemName: "forward.fill")
                }
                .help("Next phrase")
                .accessibilityLabel("Next phrase")
                .disabled(!hasPlayableQueue)
            }
        }
        .background {
            PhraseVaultWindowTitle(phraseCount: store.phrases.count)
                .frame(width: 0, height: 0)
        }
        .alert(playlistPromptTitle, isPresented: $showingNewPlaylistAlert) {
            TextField(playlistPromptPlaceholder, text: playlistPromptText)
                .onChange(of: recapCommand) { _, _ in recapCommandError = nil }
            Button("Cancel", role: .cancel) {
                playlistIDBeingRenamed = nil
                recapCommandError = nil
            }
            Button(playlistPromptActionTitle) {
                switch playlistPromptMode {
                case .create:
                    _ = store.createPlaylist(name: newPlaylistName)
                case .rename:
                    guard let playlistIDBeingRenamed else { return }
                    store.renamePlaylist(id: playlistIDBeingRenamed, name: newPlaylistName)
                case .recap:
                    do {
                        let playlist = try store.activateRecapPlaylist(command: recapCommand)
                        store.activePlaylistID = playlist.id
                        currentPlaylistIndex = 0
                        stopPlaylistPlayback()
                        showingPlaylistOnly = true
                        recapCommandError = nil
                    } catch {
                        recapCommandError = error.localizedDescription
                    }
                }
                playlistIDBeingRenamed = nil
            }
        }
        .alert("Delete phrase from All Phrases?", isPresented: Binding(
            get: { phrasePendingDeletion != nil },
            set: { presented in
                if !presented { phrasePendingDeletion = nil }
            }
        )) {
            Button("Cancel", role: .cancel) {
                phrasePendingDeletion = nil
            }
            Button("Delete Phrase", role: .destructive) {
                if let phrase = phrasePendingDeletion {
                    store.deletePhrase(id: phrase.id)
                }
                phrasePendingDeletion = nil
            }
        } message: {
            Text(deletePhraseConfirmationMessage)
        }
        .alert("Merge duplicate phrases?", isPresented: $isShowingMergeConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Merge Duplicates", role: .destructive) {
                let removed = store.mergeDuplicatePhrases()
                mergeFeedbackMessage = removed > 0 ? "Merged \(removed) duplicates" : "Nothing merged"
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    mergeFeedbackMessage = nil
                }
            }
        } message: {
            Text("Phrases with the same Hanzi saved under different target languages will be merged into one record (translations and notes combined, playlists and breakdown steps remapped). Timestamped backups of phrases.json and playlists.json are written to Application Support/HjarnaTalk/backups/ first.")
        }
        .sheet(item: $evaluationContext) { context in
            NaturalnessEvaluationSheet(context: context)
        }
        .sheet(isPresented: $showingEvaluationHistory) {
            NaturalnessHistorySheet()
        }
        .overlay(alignment: .top) {
            if let recapCommandError {
                Text(recapCommandError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .padding(.top, 8)
                    .accessibilityIdentifier("recapCommandError")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("HTRemoteCommand"))) { notification in
            guard let command = notification.object as? String else { return }
            switch command {
            case "PREV":
                stepPlaylist(direction: -1)
            case "NEXT":
                stepPlaylist(direction: 1)
            case "STOP_PLAYLIST_FOR_STEP":
                // HT Main chunk stepping or YouTube clip capture takes over
                // speech: pause the playlist task in place (same as the pause
                // button), keeping the current phrase/index so ↑/↓ can
                // continue from here.
                if isPlaylistPlaying {
                    playlistTask?.cancel()
                    playlistTask = nil
                    isPlaylistPlaying = false
                    isPlaylistPaused = true
                    store.isCurrentPlaybackTranslationsLoading = false
                    SpeechSynthesisService.shared.stopCurrentPlayback()
                    clearVaultSpeechHighlight()
                }
            case "TOGGLE":
                togglePlaylistPlayback()
            case "TOGGLE_RANDOM_VOICE":
                if !isPlaylistPlaying {
                    voiceMode = voiceMode == .random ? .selected : .random
                }
            case "PIMSLEUR":
                if !isPlaylistPlaying { isPimsleurEnabled.toggle() }
            case "REPEAT_1":
                if !isPlaylistPlaying { phraseRepeatCount = 1 }
            case "REPEAT_2":
                if !isPlaylistPlaying { phraseRepeatCount = 2 }
            case "REPEAT_3":
                if !isPlaylistPlaying { phraseRepeatCount = 3 }
            default:
                break
            }
        }
        .onChange(of: isPlaylistPlaying) { _, isPlaying in
            store.isPlaylistPlaybackPlaying = isPlaying
        }
        .onChange(of: isPimsleurEnabled) { _, isEnabled in
            store.pimsleurModeEnabled = isEnabled
            if isEnabled { isCustomBreakdownEnabled = false }
        }
        .onChange(of: isCustomBreakdownEnabled) { _, isEnabled in
            if isEnabled { isPimsleurEnabled = false }
        }
        .onChange(of: phraseRepeatCount) { _, repeatCount in
            store.phraseRepeatCount = repeatCount
        }
        .onChange(of: voiceMode) { _, mode in
            store.voiceMode = mode.rawValue
        }
        .onChange(of: isTranslationBeforeEnabled) { _, isEnabled in
            store.translationBeforeEnabled = isEnabled
        }
        .onChange(of: isTranslationAfterEnabled) { _, isEnabled in
            store.translationAfterEnabled = isEnabled
        }
        .onChange(of: scrollSpeed) { _, speed in
            store.scrollSpeed = min(max(speed, 1.0), 5.0)
        }
        // Switching scopes changes the playback queue; stop any hidden run and
        // align the index with the currently selected phrase in the new queue.
        .onChange(of: showingPlaylistOnly) { _, _ in
            if isPlaylistPlaying {
                playlistRunID = UUID()
                playlistTask?.cancel()
                playlistTask = nil
                isPlaylistPlaying = false
                isPlaylistPaused = true
                SpeechSynthesisService.shared.stopCurrentPlayback()
                clearVaultSpeechHighlight()
            }
            if let selectedPhraseID,
               let index = activePlaybackQueue.firstIndex(where: { $0.id == selectedPhraseID }) {
                currentPlaylistIndex = index
            } else {
                currentPlaylistIndex = 0
            }
        }
        // Mouse clicks and Up/Down arrows both change `selectedPhraseID`
        // through List(selection:), so both access this one play/select path.
        .onChange(of: selectedPhraseID) { _, newID in
            guard let newID, newID != store.currentlyPlayingPhraseID,
                  let phrase = store.phrases.first(where: { $0.id == newID }) else { return }
            selectAndPlayPhrase(phrase)
        }
        // When automatic playlist playback advances, carry the list selection
        // along so the next click or arrow step starts from that phrase.
        .onChange(of: store.currentlyPlayingPhraseID) { _, playingID in
            guard let playingID, selectedPhraseID != playingID else { return }
            selectedPhraseID = playingID
        }
        .onAppear {
            PVScrollAccelerator.shared.install()
        }
        .onDisappear {
            PVScrollAccelerator.shared.uninstall()
        }
        .onAppear {
            store.isPlaylistPlaybackPlaying = isPlaylistPlaying
            store.pimsleurModeEnabled = isPimsleurEnabled
            store.phraseRepeatCount = phraseRepeatCount
            store.translationBeforeEnabled = isTranslationBeforeEnabled
            store.translationAfterEnabled = isTranslationAfterEnabled
            store.voiceMode = voiceMode.rawValue
            store.playbackTranslationLanguages = selectedPlaybackTranslationLanguages
        }
        .onAppear {
            guard let settings = store.loadPVSettings() else { return }
            
            isPimsleurEnabled = settings.pimsleurEnabled
            isCustomBreakdownEnabled = settings.customBreakdownEnabled
            phraseRepeatCount = settings.repeatCount
            isTranslationBeforeEnabled = settings.translationBeforeEnabled
            isTranslationAfterEnabled = settings.translationAfterEnabled
            voiceMode = VoiceMode(rawValue: settings.voiceMode) ?? .selected
            store.setPlaybackTranslationLanguages(settings.translationLanguages)
            store.setRowTranslationLanguage(settings.rowTranslationLanguage)
            showingPlaylistOnly = settings.showingPlaylistOnly
            showingPhraseDates = settings.showingPhraseDates
            showingPhraseNumbers = settings.showingPhraseNumbers
            scrollSpeed = min(max(settings.scrollSpeed, 1.0), 5.0)
            store.scrollSpeed = scrollSpeed
            
            if !store.restorePersistedTargetPlaylist(),
               let id = settings.activePlaylistID,
               store.playlists.contains(where: { $0.id == id }) {
                store.activePlaylistID = id
            }
            
            store.pimsleurModeEnabled = isPimsleurEnabled
            store.phraseRepeatCount = phraseRepeatCount
            store.translationBeforeEnabled = isTranslationBeforeEnabled
            store.translationAfterEnabled = isTranslationAfterEnabled
            store.voiceMode = voiceMode.rawValue
            store.playbackTranslationLanguages = selectedPlaybackTranslationLanguages
        }
        .onChange(of: pvSettings) { _, settings in
            store.savePVSettings(settings)
        }
    }
    
    private var pvSettings: PVSettings {
        PVSettings(
            pimsleurEnabled: isPimsleurEnabled,
            customBreakdownEnabled: isCustomBreakdownEnabled,
            repeatCount: phraseRepeatCount,
            translationBeforeEnabled: isTranslationBeforeEnabled,
            translationAfterEnabled: isTranslationAfterEnabled,
            voiceMode: voiceMode.rawValue,
            translationLanguages: selectedPlaybackTranslationLanguages,
            rowTranslationLanguage: store.rowTranslationLanguage,
            activePlaylistID: store.activePlaylistID,
            showingPlaylistOnly: showingPlaylistOnly,
            showingPhraseDates: showingPhraseDates,
            showingPhraseNumbers: showingPhraseNumbers,
            scrollSpeed: scrollSpeed
        )
    }

    private var activePlaylistHasPhrases: Bool {
        guard let playlistID = store.activePlaylistID else { return false }
        return !store.resolvedPhrasesForPlaylist(playlistID).isEmpty
    }

    /// Whichever queue the transport controls should act on: the transient
    /// search-results queue while search playback is engaged, otherwise the
    /// active playlist.
    private var hasPlayableQueue: Bool {
        if isSearchPlayback { return !searchPlaybackPhrases.isEmpty }
        return activePlaylistHasPhrases
    }

    /// Expands the first Hanzi character of a Sound-mode query to its
    /// homophone set. The dictionary read happens once; afterwards the
    /// index makes each expansion a cheap lookup.
    private func updateSoundSearchExpansion() {
        soundSearchExpansionTask?.cancel()
        guard searchMode == .sound else {
            soundSearchHomophones = []
            return
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let target = query.first(where: { ChineseDriftService.isHanzi($0) }) else {
            soundSearchHomophones = []
            return
        }
        // Drop the previous character's set immediately so a stale expansion
        // never filters results while the new one loads.
        soundSearchHomophones = []
        let includeOtherTones = soundSearchIncludesOtherTones
        soundSearchExpansionTask = Task {
            let expanded = await ChineseDriftService.shared
                .homophones(of: String(target), sameTone: !includeOtherTones)
            guard !Task.isCancelled else { return }
            soundSearchHomophones = expanded
        }
    }

    /// Mirrors VaultListView's search scope: a non-empty query always
    /// searches all phrases, regardless of Playlist/All Phrases scope.
    private var searchResultPhrases: [SavedPhrase] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        if searchMode == .sound, !soundSearchHomophones.isEmpty {
            return store.phrases.filter { $0.matchesVaultSoundSearch(soundSearchHomophones) }
        }
        return store.phrases.filter { $0.matchesVaultSearch(query) }
    }

    private var searchPlaybackButtonTitle: String {
        if isSearchPlayback, isPlaylistPlaying { return "Pause" }
        if isSearchPlayback, isPlaylistPaused,
           searchResultPhrases.map(\.id) == searchPlaybackPhrases.map(\.id) { return "Resume" }
        let count = searchResultPhrases.count
        return count == 1 ? "Play 1 result" : "Play \(count) results"
    }

    private func playlistDisplayName(_ playlist: Playlist) -> String {
        "\(playlist.name) (\(store.resolvedPhrasesForPlaylist(playlist.id).count))"
    }

    private var playlistPromptTitle: String {
        switch playlistPromptMode {
        case .create: return "Create New Playlist"
        case .rename: return "Rename Playlist"
        case .recap: return "Create Recap Playlist"
        }
    }

    private var playlistPromptPlaceholder: String {
        switch playlistPromptMode {
        case .create, .rename: return "Playlist Name"
        case .recap: return "Recap 7 days or June 2026"
        }
    }

    private var playlistPromptActionTitle: String {
        switch playlistPromptMode {
        case .create, .recap: return "Create"
        case .rename: return "Save"
        }
    }

    private var playlistPromptText: Binding<String> {
        Binding(
            get: { playlistPromptMode == .recap ? recapCommand : newPlaylistName },
            set: { value in
                if playlistPromptMode == .recap {
                    recapCommand = value
                } else {
                    newPlaylistName = value
                }
            }
        )
    }
    
    private var openRouterKeyEntryView: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("OpenRouter API key")
                .font(.headline)
            Text("Paste a free key from openrouter.ai. HT stores it in your login Keychain as an HT-created item (service com.mikko.HT.openrouter, account openrouter), so later AI translations don't prompt. Used only when you press the sparkles button in HT Main; results are cached per text.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("sk-or-v1-…", text: $openRouterKeyInput)
                .textFieldStyle(.roundedBorder)
                .frame(width: 300)
            if openRouterKeySaveFailed {
                Text("Could not save to Keychain. Delete the old Terminal-created item first, then try again: security delete-generic-password -a openrouter -s com.mikko.HT.openrouter")
                    .font(.caption2)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel") {
                    openRouterKeyInput = ""
                    openRouterKeySaveFailed = false
                    showOpenRouterKeyEntry = false
                }
                Button("Save to Keychain") {
                    let status = OpenRouterTranslationService.shared.saveAPIKey(openRouterKeyInput)
                    if status == 0 {
                        openRouterKeyInput = ""
                        openRouterKeySaveFailed = false
                        showOpenRouterKeyEntry = false
                    } else {
                        openRouterKeySaveFailed = true
                    }
                }
                .disabled(openRouterKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
    }

    private func togglePlaybackTranslationLanguage(_ code: String) {
        var codes = selectedPlaybackTranslationLanguages
        if let index = codes.firstIndex(of: code) {
            codes.remove(at: index)
        } else {
            codes.append(code)
        }
        store.setPlaybackTranslationLanguages(codes)
    }

    private func resolvePlaybackTranslations(
        for phrase: SavedPhrase,
        sourceLanguage: String,
        selectedLanguages: [String]
    ) async -> [PlaybackTranslation] {
        var translations: [PlaybackTranslation] = []

        for code in selectedLanguages {
            guard !Task.isCancelled else { break }
            guard let option = playbackTranslationOptions.first(where: { $0.code == code }) else { continue }

            if code == "areaB" {
                translations.append(PlaybackTranslation(
                    id: code,
                    label: option.title,
                    languageCode: phrase.targetLanguage,
                    text: phrase.translation
                ))
                continue
            }

            let text: String
            if code == sourceLanguage {
                text = phrase.hanzi
            } else {
                let cacheKey = "\(phrase.id.uuidString)|\(phrase.hanzi)|\(sourceLanguage)|\(code)"
                if let saved = store.generatedTranslation(
                    for: phrase.id,
                    languageCode: code,
                    sourceText: phrase.hanzi,
                    sourceLanguage: sourceLanguage
                ) {
                    playbackTranslationCache[cacheKey] = saved
                    text = saved
                } else if let cached = playbackTranslationCache[cacheKey] {
                    text = cached
                } else {
                    let translatedText: String
                    do {
                        translatedText = try await TranslatorService.shared.translate(
                            text: phrase.hanzi,
                            from: sourceLanguage,
                            to: code
                        )
                    } catch {
                        translatedText = ""
                    }
                    guard !Task.isCancelled else { break }
                    if !translatedText.isEmpty {
                        playbackTranslationCache[cacheKey] = translatedText
                        store.saveGeneratedTranslation(
                            translatedText,
                            for: phrase.id,
                            languageCode: code,
                            sourceText: phrase.hanzi,
                            sourceLanguage: sourceLanguage
                        )
                    }
                    text = translatedText
                }
            }

            translations.append(PlaybackTranslation(
                id: code,
                label: option.title,
                languageCode: code,
                text: text
            ))
        }

        return translations
    }

    private func pimsleurChunks(for phrase: String) -> [String] {
        AppleChineseTokenizer.shared.tokenize(phrase).filter { chunk in
            chunk.unicodeScalars.contains {
                CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)
            }
        }
    }

    private func pimsleurChunkStartOffsets(for phrase: String, chunks: [String]) -> [Int] {
        var offsets: [Int] = []
        var searchStart = phrase.startIndex
        for chunk in chunks {
            guard let range = phrase.range(of: chunk, range: searchStart..<phrase.endIndex) else { continue }
            offsets.append(phrase.distance(from: phrase.startIndex, to: range.lowerBound))
            searchStart = range.upperBound
        }
        return offsets
    }

    private func randomChineseVoicesForPlayback() -> [AVSpeechSynthesisVoice] {
        guard voiceMode == .random else { return [] }
        return AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.lowercased().hasPrefix("zh")
            && !$0.identifier.contains("com.apple.eloquence")
        }
    }

    private func playbackVoiceIdentifier(
        for language: String,
        chineseVoices: [AVSpeechSynthesisVoice]
    ) -> String? {
        let selectedVoice = model.voiceIdentifier(for: language)
        guard voiceMode == .random,
              language.lowercased().hasPrefix("zh") else {
            return selectedVoice
        }
        let candidates = chineseVoices.filter {
            $0.identifier != lastRandomizedChineseVoiceIdentifier
        }
        guard let voiceIdentifier = (candidates.isEmpty ? chineseVoices : candidates)
            .randomElement()?.identifier else {
            return selectedVoice
        }
        lastRandomizedChineseVoiceIdentifier = voiceIdentifier
        return voiceIdentifier
    }

    private func clearVaultSpeechHighlight() {
        store.currentlySpeakingPhraseID = nil
        store.speechHighlightRange = nil
    }

    private func speakPlaylistText(
        _ text: String,
        language: String,
        rate: Double,
        chineseVoices: [AVSpeechSynthesisVoice],
        phraseID: UUID? = nil,
        rangeBaseOffset: Int = 0,
        onComplete: (() -> Void)? = nil
    ) {
        SpeechSynthesisService.shared.speak(
            text: text,
            language: language,
            rate: rate,
            voiceIdentifier: playbackVoiceIdentifier(for: language, chineseVoices: chineseVoices),
            onSpeechRange: { range in
                guard let phraseID, store.currentlySpeakingPhraseID == phraseID else { return }
                let mapped = range.map {
                    NSRange(location: $0.location + rangeBaseOffset, length: $0.length)
                }
                store.speechHighlightRange = mapped
                // Mirror word highlight into the target HT Main Area A, so
                // listening/practicing can stay in one window. Only the
                // actively-playing phrase updates the active HT window.
                if store.currentlyPlayingPhraseID == phraseID {
                    NotificationCenter.default.post(
                        name: Notification.Name("HTPlaybackRangeForAreaA"),
                        object: [
                            "windowID": WindowLinkState.shared.activeWindowID as Any,
                            "phraseID": phraseID.uuidString,
                            "range": mapped.map { ["location": $0.location, "length": $0.length] } as Any
                        ]
                    )
                }
            },
            onComplete: {
                if let phraseID, store.currentlySpeakingPhraseID == phraseID {
                    store.speechHighlightRange = nil
                    if store.currentlyPlayingPhraseID == phraseID {
                        NotificationCenter.default.post(
                            name: Notification.Name("HTPlaybackRangeForAreaA"),
                            object: [
                                "windowID": WindowLinkState.shared.activeWindowID as Any,
                                "phraseID": phraseID.uuidString
                            ]
                        )
                    }
                }
                onComplete?()
            }
        )
    }

    private func togglePlaylistPlayback() {
        if isPlaylistPlaying {
            playlistRunID = UUID()
            playlistTask?.cancel()
            playlistTask = nil
            isPlaylistPlaying = false
            isPlaylistPaused = true
            store.isCurrentPlaybackTranslationsLoading = false
            SpeechSynthesisService.shared.stopCurrentPlayback()
            clearVaultSpeechHighlight()
            return
        }

        if isSearchPlayback {
            resumeSearchPlayback()
            return
        }

        // Playback follows the visible scope: active playlist in Playlist mode,
        // all phrases in displayed order in All Phrases mode.
        let phrases = activePlaybackQueue
        guard !phrases.isEmpty else { return }
        startPlayback(of: phrases, playlistID: showingPlaylistOnly ? store.activePlaylistID : nil, initialIndex: currentPlaylistIndex)
    }

    /// Plays the current search results in displayed order as a transient
    /// playlist, using the same Before/After, repeat, Pimsleur, Breakdown
    /// and voice settings as playlist playback. Nothing is saved: the
    /// queue is a snapshot of the filtered phrases at press time.
    private func toggleSearchPlayback() {
        if isPlaylistPlaying, isSearchPlayback {
            togglePlaylistPlayback() // pause branch
            return
        }
        if isSearchPlayback, isPlaylistPaused,
           searchResultPhrases.map(\.id) == searchPlaybackPhrases.map(\.id) {
            resumeSearchPlayback()
            return
        }
        let results = searchResultPhrases
        guard !results.isEmpty else { return }
        searchPlaybackPhrases = results
        isSearchPlayback = true
        startPlayback(of: results, playlistID: store.activePlaylistID, initialIndex: 0)
    }

    private func resumeSearchPlayback() {
        let phrases = searchPlaybackPhrases
        guard !phrases.isEmpty else {
            stopPlaylistPlayback()
            return
        }
        startPlayback(of: phrases, playlistID: store.activePlaylistID, initialIndex: currentPlaylistIndex)
    }

    private func startPlayback(of phrasesToPlay: [SavedPhrase], playlistID: UUID?, initialIndex: Int) {
        playlistTask?.cancel()
        playlistTask = nil
        SpeechSynthesisService.shared.stopCurrentPlayback()
        clearVaultSpeechHighlight()
        guard !phrasesToPlay.isEmpty else { return }
        currentPlaylistIndex = phrasesToPlay.indices.contains(initialIndex) ? initialIndex : 0

        isPlaylistPlaying = true
            isPlaylistPaused = false
            let runID = UUID()
            playlistRunID = runID
            let selectedPimsleurEnabled = isPimsleurEnabled
            let selectedCustomBreakdownEnabled = isCustomBreakdownEnabled
            let selectedBeforeEnabled = isTranslationBeforeEnabled
            let selectedAfterEnabled = isTranslationAfterEnabled
            let selectedPhraseRepeatCount = phraseRepeatCount
            let selectedTranslationLanguages = selectedPlaybackTranslationLanguages
            
            playlistTask = Task { @MainActor in
                defer {
                    if playlistRunID == runID && !isPlaylistPaused {
                        isPlaylistPlaying = false
                        playlistTask = nil
                    }
                }

                while !Task.isCancelled, playlistRunID == runID {
                    let startIndex = currentPlaylistIndex
                    for index in startIndex..<phrasesToPlay.count {
                        if Task.isCancelled || playlistRunID != runID { break }
                        currentPlaylistIndex = index
                        let phrase = phrasesToPlay[index]
                        store.currentlyPlayingPhraseID = phrase.id
                        store.pimsleurSuffixStartOffset = nil
                        store.currentlySpeakingPhraseID = phrase.id
                        store.speechHighlightRange = nil

                        var payload: [String: Any] = [
                            "windowID": WindowLinkState.shared.activeWindowID as Any,
                            "text": phrase.hanzi,
                            "phraseID": phrase.id.uuidString
                        ]
                        payload["notes"] = phrase.notesIncludingEvaluation(phrase.notes)
                        NotificationCenter.default.post(
                            name: Notification.Name("LoadPhraseToAreaA"),
                            object: payload
                        )

                        let sourceLanguage = phrase.playbackSourceLanguage
                        store.currentPlaybackTranslations = []
                        store.isCurrentPlaybackTranslationsLoading = selectedTranslationLanguages.contains { $0 != "areaB" }
                        let playbackTranslations = await resolvePlaybackTranslations(
                            for: phrase,
                            sourceLanguage: sourceLanguage,
                            selectedLanguages: selectedTranslationLanguages
                        )
                        if Task.isCancelled {
                            if playlistRunID == runID {
                                store.isCurrentPlaybackTranslationsLoading = false
                            }
                            break
                        }
                        store.currentPlaybackTranslations = playbackTranslations
                        store.isCurrentPlaybackTranslationsLoading = false

                        let chineseVoices = randomChineseVoicesForPlayback()

                        let currentSpeechRate = store.speechRate

                        let shortGapNs: UInt64 = 1_500_000_000
                        let pauseFor: (Double) async -> Void = { seconds in
                            let boundedSeconds = min(max(seconds, 0), 60)
                            guard boundedSeconds > 0 else { return }
                            try? await Task.sleep(nanoseconds: UInt64(boundedSeconds * 1_000_000_000))
                        }

                        let speakSourceText: (String, Int) async -> Void = { text, baseOffset in
                            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                                if Task.isCancelled {
                                    continuation.resume()
                                    return
                                }
                                speakPlaylistText(
                                    text,
                                    language: sourceLanguage,
                                    rate: currentSpeechRate,
                                    chineseVoices: chineseVoices,
                                    phraseID: phrase.id,
                                    rangeBaseOffset: baseOffset
                                ) {
                                    continuation.resume()
                                }
                            }
                        }
                        let speakSource = {
                            await speakSourceText(phrase.hanzi, 0)
                        }

                        let speakSourceRepeated: () async -> Void = {
                            for repetition in 0..<selectedPhraseRepeatCount {
                                if Task.isCancelled { break }

                                await speakSource()

                                if Task.isCancelled { break }

                                if repetition < selectedPhraseRepeatCount - 1 {
                                    try? await Task.sleep(nanoseconds: 400_000_000)
                                }
                            }
                        }

                        let speakTranslations = {
                            for (index, translation) in playbackTranslations.enumerated() {
                                if Task.isCancelled { break }
                                guard !translation.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }

                                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                                    if Task.isCancelled {
                                        continuation.resume()
                                        return
                                    }
                                    speakPlaylistText(
                                        translation.text,
                                        language: translation.languageCode,
                                        rate: currentSpeechRate,
                                        chineseVoices: chineseVoices
                                    ) {
                                        continuation.resume()
                                    }
                                }

                                if Task.isCancelled { break }
                                let hasFollowingTranslation = playbackTranslations.dropFirst(index + 1).contains {
                                    !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                }
                                if hasFollowingTranslation {
                                    try? await Task.sleep(nanoseconds: 400_000_000)
                                }
                            }
                        }

                        let hasValidTranslation = playbackTranslations.contains {
                            !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        }

                        if selectedCustomBreakdownEnabled {
                            if selectedBeforeEnabled && hasValidTranslation {
                                await speakTranslations()
                                if Task.isCancelled { break }
                                try? await Task.sleep(nanoseconds: shortGapNs)
                                if Task.isCancelled { break }
                            }

                            let customSteps = playlistID.flatMap { store.phraseBreakdown(for: phrase.id, in: $0) }?.steps ?? []
                            if customSteps.isEmpty {
                                await speakSourceRepeated()
                            } else {
                                for step in customSteps {
                                    if Task.isCancelled { break }
                                    await pauseFor(step.pauseBefore)
                                    if Task.isCancelled { break }
                                    if !step.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        let stepOffset = phrase.hanzi.range(of: step.text)?.lowerBound.utf16Offset(in: phrase.hanzi) ?? 0
                                        await speakSourceText(step.text, stepOffset)
                                    }
                                    if Task.isCancelled { break }
                                    await pauseFor(step.pauseAfter)
                                }
                            }
                            if Task.isCancelled { break }

                            if selectedAfterEnabled && hasValidTranslation {
                                try? await Task.sleep(nanoseconds: shortGapNs)
                                if Task.isCancelled { break }
                                await speakTranslations()
                            }
                        } else if selectedPimsleurEnabled {
                            if selectedBeforeEnabled && hasValidTranslation {
                                await speakTranslations()
                                if Task.isCancelled { break }
                                // Anticipation pause scaled to the estimated
                                // Chinese speaking duration (HT's highlight
                                // sweep uses ~8 chars/sec x speech-rate).
                                let estimatedDuration = Double(phrase.hanzi.count) / (8.0 * max(currentSpeechRate, 0.05))
                                let anticipationPause = min(max(estimatedDuration * 1.5, 1.5), 8.0)
                                try? await Task.sleep(for: .seconds(anticipationPause))
                                if Task.isCancelled { break }
                            }

                            store.pimsleurSuffixStartOffset = 0
                            await speakSource()
                            if Task.isCancelled { break }
                            try? await Task.sleep(nanoseconds: 500_000_000)
                            if Task.isCancelled { break }

                            let chunks = sourceLanguage == "zh" ? pimsleurChunks(for: phrase.hanzi) : []
                            let chunkStartOffsets = pimsleurChunkStartOffsets(for: phrase.hanzi, chunks: chunks)
                            if chunks.count > 1 {
                                var accumulated = ""
                                for (chunkIndex, chunk) in chunks.enumerated().reversed() {
                                    if Task.isCancelled { break }
                                    let chunkOffset = chunkIndex < chunkStartOffsets.count ? chunkStartOffsets[chunkIndex] : 0
                                    store.pimsleurSuffixStartOffset = chunkOffset
                                    accumulated = chunk + accumulated
                                    await speakSourceText(accumulated, chunkOffset)
                                    if Task.isCancelled { break }
                                    try? await Task.sleep(nanoseconds: 400_000_000)
                                }
                            }
                            if Task.isCancelled { break }

                            store.pimsleurSuffixStartOffset = 0
                            await speakSourceRepeated()
                            if Task.isCancelled { break }

                            if selectedAfterEnabled && hasValidTranslation {
                                try? await Task.sleep(nanoseconds: shortGapNs)
                                if Task.isCancelled { break }
                                await speakTranslations()
                            }
                        } else {
                            if selectedBeforeEnabled && hasValidTranslation {
                                await speakTranslations()
                                if Task.isCancelled { break }
                                try? await Task.sleep(nanoseconds: shortGapNs)
                                if Task.isCancelled { break }
                            }

                            await speakSourceRepeated()
                            if Task.isCancelled { break }

                            if selectedAfterEnabled && hasValidTranslation {
                                try? await Task.sleep(nanoseconds: shortGapNs)
                                if Task.isCancelled { break }
                                await speakTranslations()
                            }
                        }

                        if Task.isCancelled { break }

                        let baseDelay: Double = 1.2
                        let delayPerChar: Double = 0.25
                        let calculatedDelay = baseDelay + (Double(phrase.hanzi.count) * delayPerChar)
                        let hasCustomBreakdown = !(playlistID.flatMap { store.phraseBreakdown(for: phrase.id, in: $0) }?.steps.isEmpty ?? true)
                        let finalDelay = selectedCustomBreakdownEnabled && hasCustomBreakdown
                            ? 0
                            : min(max(calculatedDelay, 1.8), 6.0)
                        let nanosecondsToSleep = UInt64(finalDelay * 1_000_000_000)

                        do {
                            try await Task.sleep(nanoseconds: nanosecondsToSleep)
                        } catch {
                            break
                        }
                        if Task.isCancelled { break }
                    }
                    
                    if !Task.isCancelled {
                        currentPlaylistIndex = 0
                    }
                }
            }
    }

    @MainActor
    private func connectToMarantz() async {
        guard !isConnectingMarantz else { return }
        isConnectingMarantz = true
        defer { isConnectingMarantz = false }

        do {
            try await MarantzReceiverWake.wake()
        } catch {
            print("[MarantzRoute] Wake attempt completed.")
        }

        do {
            let switched = try await AudioObjectID.selectDefaultOutputDeviceInSystemSettings(
                named: "Marantz CINEMA 70s"
            )
            if !switched {
                marantzOutputError = "HT couldn't confirm that Marantz CINEMA 70s became the selected output."
                showingMarantzOutputError = true
            }
        } catch {
            marantzOutputError = "HT couldn't select Marantz CINEMA 70s. Check HT's Automation and Accessibility permissions in System Settings → Privacy & Security.\n\n\(error.localizedDescription)"
            showingMarantzOutputError = true
        }
    }

    /// Playback queue always matches the list currently on screen, so clicking
    /// a phrase, pressing Up/Down, and pressing Play/Prev/Next all walk the
    /// same order in both Playlist and All Phrases modes.
    private var activePlaybackQueue: [SavedPhrase] {
        if isSearchPlayback { return searchPlaybackPhrases }
        if showingPlaylistOnly {
            return store.activePlaylistID.map { store.resolvedPhrasesForPlaylist($0) } ?? []
        }
        return store.phrases
    }

    private func stepPlaylist(direction: Int) {
        let phrases = activePlaybackQueue
        guard !phrases.isEmpty else { return }
        let nextIndex = (currentPlaylistIndex + direction + phrases.count) % phrases.count
        selectAndPlayPhrase(phrases[nextIndex])
    }

    /// One selection/play path for mouse clicks, Up/Down arrows, and the
    /// Previous/Next buttons. Cancels any automatic playlist run first so
    /// playback cannot keep advancing from a stale queue elsewhere.
    private func selectAndPlayPhrase(_ phrase: SavedPhrase) {
        if isPlaylistPlaying {
            playlistRunID = UUID() // Invalidate any in-flight playlist task immediately.
            playlistTask?.cancel()
            playlistTask = nil
            isPlaylistPlaying = false
            isPlaylistPaused = true
        }

        if let index = activePlaybackQueue.firstIndex(where: { $0.id == phrase.id }) {
            currentPlaylistIndex = index
        }
        store.currentlyPlayingPhraseID = phrase.id
        selectedPhraseID = phrase.id
        store.pimsleurSuffixStartOffset = nil
        clearVaultSpeechHighlight()
        store.currentPlaybackTranslations = []
        store.isCurrentPlaybackTranslationsLoading = false

        var payload: [String: Any] = [
            "windowID": WindowLinkState.shared.activeWindowID as Any,
            "text": phrase.hanzi,
            "phraseID": phrase.id.uuidString
        ]
        payload["notes"] = phrase.notesIncludingEvaluation(phrase.notes)
        NotificationCenter.default.post(
            name: Notification.Name("LoadPhraseToAreaA"),
            object: payload
        )

        SpeechSynthesisService.shared.stopCurrentPlayback()
        speakPlaylistText(
            phrase.hanzi,
            language: phrase.playbackSourceLanguage,
            rate: store.speechRate,
            chineseVoices: randomChineseVoicesForPlayback(),
            phraseID: phrase.id
        )
    }

    private func stopPlaylistPlayback() {
        playlistRunID = UUID()
        playlistTask?.cancel()
        playlistTask = nil
        isPlaylistPlaying = false
        isPlaylistPaused = false
        currentPlaylistIndex = 0
        isSearchPlayback = false
        searchPlaybackPhrases = []
        store.currentlyPlayingPhraseID = nil
        store.pimsleurSuffixStartOffset = nil
        clearVaultSpeechHighlight()
        store.currentPlaybackTranslations = []
        store.isCurrentPlaybackTranslationsLoading = false
        SpeechSynthesisService.shared.stopCurrentPlayback()
    }
}
