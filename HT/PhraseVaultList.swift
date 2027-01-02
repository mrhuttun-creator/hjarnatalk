import SwiftUI
import AVFoundation
import AppKit

struct VaultListView: View {
    let isPlaylistPlaying: Bool
    /// Single selection state shared by mouse clicks and Up/Down arrows.
    @Binding var selectedPhraseID: SavedPhrase.ID?
    @Binding var showingPlaylistOnly: Bool
    @Binding var searchText: String
    let searchMode: VaultSearchMode
    let soundSearchHomophones: Set<String>
    let showingPhraseDates: Bool
    let showingPhraseNumbers: Bool
    let onRequestDelete: (SavedPhrase) -> Void
    let onRequestEvaluate: (SavedPhrase) -> Void
    @ObservedObject private var store = PhraseStore.shared

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var allPhraseNumbers: [UUID: Int] {
        Dictionary(uniqueKeysWithValues: store.phrases.enumerated().map { ($0.element.id, $0.offset + 1) })
    }

    private var rowReorderScope: PhraseReorderScope {
        if isSearching { return .none }
        guard showingPlaylistOnly else { return .mainList }
        return store.activePlaylistID == nil ? .none : .playlist
    }

    /// Clearing a search returns to All Phrases.
    private func handleSearchChange(from oldValue: String, to newValue: String) {
        if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !oldValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            showingPlaylistOnly = false
        }
    }

    private var phrasesInCurrentScope: [SavedPhrase] {
        guard showingPlaylistOnly, let playlistID = store.activePlaylistID else { return store.phrases }
        return store.resolvedPhrasesForPlaylist(playlistID)
    }

    private var visiblePhrases: [SavedPhrase] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let searchScope = query.isEmpty ? phrasesInCurrentScope : store.phrases
        guard !query.isEmpty else { return searchScope }
        if searchMode == .sound, !soundSearchHomophones.isEmpty {
            return searchScope.filter { $0.matchesVaultSoundSearch(soundSearchHomophones) }
        }
        return searchScope.filter { $0.matchesVaultSearch(query) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if visiblePhrases.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                          ? "bookmark.slash"
                          : "magnifyingglass")
                        .font(.system(size: 36))
                        .foregroundStyle(.tertiary)
                    Text(emptyStateMessage)
                        .font(.callout).foregroundStyle(.secondary)
                    if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("Clear Search") { searchText = "" }
                            .buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding()
            } else {
                phraseList
            }
        }
    }

    private var phraseList: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                let activeHomophones: Set<String> = searchMode == .sound ? soundSearchHomophones : []
                let activeQuery = isSearching ? searchText : ""
                List(selection: $selectedPhraseID) {
                    ForEach(visiblePhrases) { phrase in
                        PhraseRowView(
                            phrase: phrase,
                            reorderScope: rowReorderScope,
                            isPlaylistPlaying: isPlaylistPlaying,
                            isDateFilteredPlaylist: store.activePlaylist?.dateFilter != nil,
                            showingPhraseDates: showingPhraseDates,
                            allPhrasesNumber: (isSearching || showingPhraseNumbers) ? allPhraseNumbers[phrase.id] : nil,
                            searchText: activeQuery,
                            searchMode: searchMode,
                            soundSearchHomophones: activeHomophones,
                            onRequestDelete: onRequestDelete,
                            onRequestEvaluate: onRequestEvaluate
                        )
                        .id(phrase.id)
                    }
                }
                .listStyle(.inset)
                .onChange(of: selectedPhraseID) { _, newID in
                    // Keep the single native selection visible when playback or
                    // toolbar buttons move it; for visible rows this is a no-op.
                    guard let newID else { return }
                    DispatchQueue.main.async {
                        proxy.scrollTo(newID)
                    }
                }
                .onChange(of: searchText) { oldValue, newValue in
                    handleSearchChange(from: oldValue, to: newValue)
                }
            }
        }
    }

    private var emptyStateMessage: String {
        if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "No matching phrases"
        }
        return showingPlaylistOnly ? "No phrases in this playlist" : "No phrases found"
    }
}

// MARK: - Phrase Row Component
enum PhraseReorderScope {
    case none
    case playlist
    case mainList
}

/// Keeps track of the last voice used by a row's one-shot and looped Chinese
/// playback so consecutive spoken segments do not get the same voice twice.
private final class ChineseRowVoiceChooser {
    private var lastIdentifier: String?

    func nextIdentifier(language: String, selected: String?, randomize: Bool) -> String? {
        guard randomize, language.lowercased().hasPrefix("zh") else { return selected }

        let voices = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.lowercased().hasPrefix("zh")
                && !$0.identifier.contains("com.apple.eloquence")
        }
        let candidates = voices.filter { $0.identifier != lastIdentifier }
        let chosen = (candidates.isEmpty ? voices : candidates)
            .randomElement()?.identifier ?? selected
        lastIdentifier = chosen
        return chosen
    }
}

struct PhraseRowView: View {
    let phrase: SavedPhrase
    var reorderScope: PhraseReorderScope = .none
    var isPlaylistPlaying = false
    var isDateFilteredPlaylist = false
    let showingPhraseDates: Bool
    var allPhrasesNumber: Int? = nil
    var searchText: String = ""
    var searchMode: VaultSearchMode = .text
    var soundSearchHomophones: Set<String> = []
    var onRequestDelete: ((SavedPhrase) -> Void)? = nil
    var onRequestEvaluate: ((SavedPhrase) -> Void)? = nil
    @ObservedObject private var store = PhraseStore.shared
    @EnvironmentObject var model: HTModel
    @State private var rowVoiceChooser = ChineseRowVoiceChooser()
    @State private var isEditingNotes = false
    @State private var tempNotes = ""
    @State private var isEditingTranslation = false
    @State private var tempTranslation = ""
    @State private var autoTranslation = ""
    @State private var isBreakdownExpanded = false

    private var notesEditorHeight: CGFloat {
        let lineCount = tempNotes.split(separator: "\n", omittingEmptySubsequences: false).count
        return CGFloat(min(max(lineCount, 1), 6)) * 16 + 12
    }

    private static let compactDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM yyyy"
        return formatter
    }()

    private static let fullDateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        return formatter
    }()

    private var formattedCompactDate: String {
        Self.compactDateFormatter.string(from: phrase.dateAdded)
    }

    private var formattedHoverDateTime: String {
        Self.fullDateTimeFormatter.string(from: phrase.dateAdded)
    }

    private var hasAnyNotes: Bool {
        !phrase.notesIncludingEvaluation(phrase.notes).isEmpty
    }

    /// Global PV setting unless this row has an explicit override.
    private var effectiveTranslationLanguage: String {
        phrase.displayTranslationLanguage ?? store.rowTranslationLanguage
    }

    private var translationTaskKey: String {
        "\(phrase.id.uuidString)|\(phrase.hanzi)|\(effectiveTranslationLanguage)"
    }

    /// Apple on-device target for this row. "Area B" normally uses the saved
    /// text; a phrase with no saved Area B falls back to its own target language
    /// so newly saved phrases are never blank.
    private var autoTranslationTarget: String? {
        let code = effectiveTranslationLanguage
        if code == "areaB" {
            return phrase.translation.isEmpty
                ? String(phrase.targetLanguage.lowercased().prefix(2))
                : nil
        }
        if code == phrase.playbackSourceLanguage { return nil }
        return code
    }

    private func cachedAutoTranslation(_ code: String) -> String? {
        guard let text = store.generatedTranslation(
            for: phrase.id,
            languageCode: code,
            sourceText: phrase.hanzi,
            sourceLanguage: phrase.playbackSourceLanguage
        ), !text.isEmpty else { return nil }
        return text
    }

    private var displayedTranslation: String {
        if effectiveTranslationLanguage == "areaB", !phrase.translation.isEmpty {
            return phrase.translation
        }
        if effectiveTranslationLanguage == phrase.playbackSourceLanguage {
            return phrase.hanzi
        }
        if let target = autoTranslationTarget {
            if target == phrase.playbackSourceLanguage { return phrase.hanzi }
            if let cached = cachedAutoTranslation(target) { return cached }
        }
        return autoTranslation
    }

    private var naturalness: ChineseNaturalness? {
        guard let raw = phrase.naturalnessBadge else { return nil }
        return ChineseNaturalness(rawValue: raw)
    }

    private var naturalnessHelp: String {
        guard let naturalness else { return "Not evaluated — ask Google whether this is natural Chinese" }
        var parts = [naturalness.rawValue]
        if let note = phrase.naturalnessNote, !note.isEmpty { parts.append(note) }
        if let date = phrase.naturalnessEvaluatedAt {
            parts.append("Evaluated \(Self.fullDateTimeFormatter.string(from: date))")
        }
        return parts.joined(separator: "\n")
    }

    private var hanziDisplay: Text {
        let text = phrase.hanzi

        // Word-level highlight supplied by SpeechSynthesisService (including the
        // local timer sweep for Chinese/Finnish voices with poor range callbacks).
        if store.currentlySpeakingPhraseID == phrase.id,
           let range = store.speechHighlightRange {
            let nsText = text as NSString
            let location = min(max(0, range.location), nsText.length)
            let length = min(max(0, range.length), nsText.length - location)
            if length > 0 {
                let start = String.Index(utf16Offset: location, in: text)
                let end = String.Index(utf16Offset: location + length, in: text)
                let before = Text(String(text[..<start]))
                let active = Text(String(text[start..<end]))
                    .foregroundColor(.accentColor)
                    .bold()
                    .underline(color: .accentColor)
                return before + active + Text(String(text[end...]))
            }
        }

        guard store.currentlyPlayingPhraseID == phrase.id,
              let offset = store.pimsleurSuffixStartOffset,
              let start = text.index(text.startIndex, offsetBy: offset, limitedBy: text.endIndex) else {
            let matchRanges = phrase.vaultSearchHanziMatchRanges(
                query: searchText,
                soundHomophones: searchMode == .sound ? soundSearchHomophones : []
            )
            guard !matchRanges.isEmpty else { return Text(text) }
            var result = Text("")
            var cursor = text.startIndex
            for r in matchRanges where r.lowerBound >= cursor {
                if cursor < r.lowerBound {
                    result = result + Text(String(text[cursor..<r.lowerBound]))
                }
                result = result + Text(String(text[r]))
                    .foregroundColor(.yellow)
                    .bold()
                cursor = r.upperBound
            }
            if cursor < text.endIndex {
                result = result + Text(String(text[cursor..<text.endIndex]))
            }
            return result
        }
        let prefix = Text(String(text[..<start]))
        let activeSuffix = Text(String(text[start...]))
            .foregroundColor(.accentColor)
            .bold()
            .underline(color: .accentColor)
        return prefix + activeSuffix
    }

    private func speakSourceWithHighlight(repeatSpeech: Bool = false) {
        store.currentlySpeakingPhraseID = phrase.id
        store.speechHighlightRange = nil

        let rangeHandler: (NSRange?) -> Void = { range in
            guard store.currentlySpeakingPhraseID == phrase.id else { return }
            store.speechHighlightRange = range
        }
        let completion: () -> Void = {
            guard store.currentlySpeakingPhraseID == phrase.id else { return }
            store.speechHighlightRange = nil
        }

        let sourceLanguage = phrase.playbackSourceLanguage
        let selectedVoice = model.voiceIdentifier(for: sourceLanguage)
        let chooser = rowVoiceChooser
        let storeRef = store

        if repeatSpeech {
            // SpeechSynthesisService asks for a new voice before each loop, so
            // Randomize applies to every repetition, not just the first one.
            let voiceProvider: VoiceIdentifierProvider = { [weak chooser, weak storeRef] in
                chooser?.nextIdentifier(
                    language: sourceLanguage,
                    selected: selectedVoice,
                    randomize: storeRef?.voiceMode == "Random"
                ) ?? selectedVoice
            }
            SpeechSynthesisService.shared.toggleRepeat(
                text: phrase.hanzi,
                language: sourceLanguage,
                rate: store.speechRate,
                voiceIdentifier: selectedVoice,
                voiceProvider: voiceProvider,
                onSpeechRange: rangeHandler
            )
        } else {
            SpeechSynthesisService.shared.speak(
                text: phrase.hanzi,
                language: sourceLanguage,
                rate: store.speechRate,
                voiceIdentifier: chooser.nextIdentifier(
                    language: sourceLanguage,
                    selected: selectedVoice,
                    randomize: store.voiceMode == "Random"
                ),
                onSpeechRange: rangeHandler,
                onComplete: completion
            )
        }
    }

    var phraseURLs: [URL] {
        phrase.pvLinkURLs
    }

    private func openPhraseLink(_ url: URL) {
        guard url.htIsYouTubeLink else {
            NSWorkspace.shared.open(url)
            return
        }
        if !NSWorkspace.shared.open(
            [url],
            withAppBundleIdentifier: "com.apple.Safari",
            options: [],
            additionalEventParamDescriptor: nil,
            launchIdentifiers: nil
        ) {
            NSWorkspace.shared.open(url)
        }
    }

    private func linkTitle(for url: URL) -> String {
        let isYouTube = url.htIsYouTubeLink
        if isYouTube {
            return store.videoTitleCache[url] ?? url.lastPathComponent
        }
        if let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
           let host = components.host, host.contains("google."),
           let queryItems = components.queryItems,
           let q = queryItems.first(where: { $0.name == "q" })?.value {
            return q.replacingOccurrences(of: "+", with: " ")
        }
        return url.absoluteString
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 10) {
                let selectionState = store.isPhraseSelectedInActivePlaylist(phrase.id)
                Button {
                    store.togglePhraseInActivePlaylist(phrase.id)
                } label: {
                    ZStack {
                        Circle()
                            .stroke(selectionState.isSelected ? Color.accentColor : Color.secondary.opacity(0.6), lineWidth: 1.5)
                            .frame(width: 24, height: 24)
                        
                        if selectionState.isSelected, let order = selectionState.index {
                            Circle().fill(Color.accentColor.opacity(0.2)).frame(width: 20, height: 20)
                            Text("\(order)").font(.system(size: 10, weight: .bold)).foregroundColor(.accentColor)
                        } else if selectionState.isSelected, isDateFilteredPlaylist {
                            Circle().fill(Color.accentColor.opacity(0.2)).frame(width: 20, height: 20)
                            Image(systemName: "calendar").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.accentColor)
                        }
                    }
                    .padding(2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .disabled(isDateFilteredPlaylist)
                .help(isDateFilteredPlaylist ? "Recap playlists include phrases automatically by save date" : "Add or remove phrase from active playlist")

                if reorderScope == .playlist, !isDateFilteredPlaylist, selectionState.isSelected, let order = selectionState.index {
                    VStack(spacing: 0) {
                        Button {
                            store.movePhraseInActivePlaylist(phrase.id, offset: -1)
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 12, weight: .bold))
                                .frame(width: 26, height: 20)
                                .contentShape(Rectangle())
                        }
                        .disabled(order <= 1 || isPlaylistPlaying)
                        .pointingHandCursor()
                        .help("Move up in playlist")

                        Button {
                            store.movePhraseInActivePlaylist(phrase.id, offset: 1)
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 12, weight: .bold))
                                .frame(width: 26, height: 20)
                                .contentShape(Rectangle())
                        }
                        .disabled(order >= (store.activePlaylist?.orderedPhraseIDs.count ?? 0) || isPlaylistPlaying)
                        .pointingHandCursor()
                        .help("Move down in playlist")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                } else if reorderScope == .mainList,
                          let mainListIndex = store.phrases.firstIndex(where: { $0.id == phrase.id }) {
                    VStack(spacing: 0) {
                        Button {
                            store.movePhraseInMainList(phrase.id, offset: -1)
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 12, weight: .bold))
                                .frame(width: 26, height: 20)
                                .contentShape(Rectangle())
                        }
                        .disabled(mainListIndex == 0)
                        .pointingHandCursor()
                        .help("Move up in main phrase list")

                        Button {
                            store.movePhraseInMainList(phrase.id, offset: 1)
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 12, weight: .bold))
                                .frame(width: 26, height: 20)
                                .contentShape(Rectangle())
                        }
                        .disabled(mainListIndex == store.phrases.count - 1)
                        .pointingHandCursor()
                        .help("Move down in main phrase list")
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.accentColor)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let number = allPhrasesNumber {
                            Text("#\(number)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .help("Position in All Phrases")
                        }
                        hanziDisplay.font(.title3).fontWeight(.semibold)
                        Text(phrase.pinyin).font(.subheadline).foregroundStyle(.secondary)

                        if let naturalness {
                            Text(naturalness.shortLabel)
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(naturalness.pvTint.opacity(0.15), in: Capsule())
                                .foregroundStyle(naturalness.pvTint)
                                .help(naturalnessHelp)
                        }
                        
                        if showingPhraseDates {
                            Text(formattedCompactDate)
                                .font(.caption2)
                                .foregroundColor(.secondary.opacity(0.8))
                                .padding(.leading, 4)
                        }
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(displayedTranslation)
                            .font(.callout)
                            .foregroundStyle(.primary)
                        Menu {
                            Button {
                                store.setDisplayTranslationLanguage(for: phrase.id, languageCode: nil)
                            } label: {
                                let mark = phrase.displayTranslationLanguage == nil ? "☑" : "☐"
                                Text("\(mark) Global (\(pvTranslationTitle(store.rowTranslationLanguage)))")
                            }
                            ForEach(pvTranslationOptions) { option in
                                Button {
                                    store.setDisplayTranslationLanguage(for: phrase.id, languageCode: option.code)
                                } label: {
                                    let mark = phrase.displayTranslationLanguage == option.code ? "☑" : "☐"
                                    Text("\(mark) \(option.title)")
                                }
                            }
                        } label: {
                            Text(phrase.displayTranslationLanguage.map { $0 == "areaB" ? "B" : $0.uppercased() } ?? "G")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 3)
                                .background(RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.12)))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .help("Translation shown in this row (G follows the PV setting)")
                        Button {
                            tempTranslation = displayedTranslation
                            isEditingTranslation = true
                            isEditingNotes = false
                        } label: {
                            Image(systemName: "pencil")
                                .font(.caption2)
                                .padding(4)
                                .contentShape(Rectangle())
                                .foregroundStyle(Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                        .help("Edit and save as Area B")
                    }
                }

                Spacer(minLength: 4)

                VStack(alignment: .trailing, spacing: 6) {
                    HStack(spacing: 8) {
                        Button { onRequestEvaluate?(phrase) } label: {
                            Image(systemName: naturalness == nil ? "questionmark.circle" : "checkmark.seal.fill")
                                .padding(4)
                                .contentShape(Rectangle())
                                .foregroundStyle(naturalness?.pvTint ?? Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                        .help(naturalnessHelp)

                        let urls = phraseURLs

                        if urls.count == 1, let singleURL = urls.first {
                            let isYouTube = singleURL.htIsYouTubeLink
                            Button { openPhraseLink(singleURL) } label: {
                                Image(systemName: isYouTube ? "play.rectangle.fill" : "globe")
                                    .padding(4)
                                    .contentShape(Rectangle())
                                    .foregroundStyle(isYouTube ? .red : .accentColor)
                            }
                            .buttonStyle(.plain)
                            .pointingHandCursor()
                            .help(linkTitle(for: singleURL))
                        } else if urls.count > 1 {
                            Menu {
                                ForEach(urls, id: \.self) { url in
                                    let isYouTube = url.htIsYouTubeLink
                                    Button { openPhraseLink(url) } label: {
                                        Label(
                                            title: { Text(linkTitle(for: url)) },
                                            icon: { Image(systemName: isYouTube ? "play.rectangle" : "globe") }
                                        )
                                    }
                                }
                            } label: {
                                Image(systemName: "link.badge.plus")
                                    .padding(4)
                                    .contentShape(Rectangle())
                                    .foregroundColor(.accentColor)
                            }
                            .menuStyle(.borderlessButton)
                        }

                        Button { speakSourceWithHighlight() } label: {
                            Image(systemName: "speaker.wave.2.fill")
                                .padding(4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                        
                        Button { speakSourceWithHighlight(repeatSpeech: true) } label: {
                            Image(systemName: "repeat.circle")
                                .padding(4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                        .help(store.voiceMode == "Random"
                              ? "Loop this phrase with a new random Chinese voice each repetition"
                              : "Loop this phrase")

                        Button { SpeechSynthesisService.shared.speak(text: phrase.translation, language: phrase.targetLanguage, rate: store.speechRate, voiceIdentifier: model.voiceIdentifier(for: phrase.targetLanguage)) } label: {
                            Image(systemName: "speaker.wave.2")
                                .padding(4)
                                .contentShape(Rectangle())
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                    }

                    HStack(spacing: 8) {
                        Button {
                            tempNotes = phrase.notesIncludingEvaluation(phrase.notes)
                            isEditingTranslation = false
                            isEditingNotes.toggle()
                        } label: {
                            Image(systemName: hasAnyNotes ? "note.text.badge.plus" : "note.text")
                                .padding(4)
                                .contentShape(Rectangle())
                                .foregroundStyle(hasAnyNotes ? Color.accentColor : Color.secondary)
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()

                        Button {
                            var payload: [String: Any] = [
                                "windowID": WindowLinkState.shared.activeWindowID as Any,
                                "text": phrase.hanzi
                            ]
                            payload["notes"] = phrase.notesIncludingEvaluation(phrase.notes)
                            NotificationCenter.default.post(name: Notification.Name("LoadPhraseToAreaA"), object: payload)
                        } label: {
                            Image(systemName: "arrow.uturn.backward.circle")
                                .padding(4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()

                        Button {
                            guard let playlistID = store.activePlaylistID else { return }
                            store.ensurePhrase(phrase.id, in: playlistID)
                            if store.phraseBreakdown(for: phrase.id, in: playlistID) == nil {
                                store.setPhraseBreakdown(PhraseBreakdown(steps: []), for: phrase.id, in: playlistID)
                            }
                            isBreakdownExpanded.toggle()
                        } label: {
                            Image(systemName: isBreakdownExpanded ? "text.badge.minus" : "text.badge.plus")
                                .padding(4)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                        .disabled(store.activePlaylistID == nil || isPlaylistPlaying)
                        .help(isBreakdownExpanded ? "Close custom audio breakdown" : "Break down this phrase for playlist playback")

                        Button {
                            if reorderScope == .playlist, let playlistID = store.activePlaylistID {
                                store.removePhrase(phrase.id, from: playlistID)
                            } else {
                                onRequestDelete?(phrase)
                            }
                        } label: {
                            Image(systemName: reorderScope == .playlist ? "minus.circle" : "trash")
                                .padding(4)
                                .contentShape(Rectangle())
                                .foregroundColor(.red.opacity(0.8))
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                        .disabled(isDateFilteredPlaylist && reorderScope == .playlist)
                        .help(isDateFilteredPlaylist && reorderScope == .playlist
                            ? "Recap playlists include phrases automatically by save date"
                            : (reorderScope == .playlist ? "Remove from this playlist" : "Delete phrase from All Phrases"))
                    }
                }
            }

            if isEditingTranslation {
                VStack(spacing: 6) {
                    TextEditor(text: $tempTranslation)
                        .font(.callout)
                        .scrollContentBackground(.hidden)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 56)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(NSColor.textBackgroundColor)))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3), lineWidth: 1))

                    HStack {
                        Spacer()
                        Button("Cancel") { isEditingTranslation = false }
                            .font(.caption2)
                            .buttonStyle(.plain)
                            .pointingHandCursor()
                        Button("Save Translation") {
                            store.updateTranslation(for: phrase.id, translation: tempTranslation)
                            isEditingTranslation = false
                        }
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .buttonStyle(.borderedProminent)
                        .pointingHandCursor()
                        .controlSize(.mini)
                    }
                }
                .padding(.leading, 32)
                .padding(.top, 4)
            }

            if isEditingNotes {
                VStack(spacing: 6) {
                    TextEditor(text: $tempNotes)
                        .font(.caption)
                        .scrollContentBackground(.hidden)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: notesEditorHeight)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color(NSColor.textBackgroundColor)))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3), lineWidth: 1))

                    HStack {
                        if phrase.hasEvaluationDetails {
                            Button("Refresh evaluation") {
                                tempNotes = phrase.notesIncludingEvaluation(tempNotes)
                            }
                            .font(.caption2)
                            .buttonStyle(.plain)
                            .pointingHandCursor()
                            .help("Replace the evaluation block with the current rating, question, answer and similar phrases")
                        }
                        Spacer()
                        Button("Cancel") { isEditingNotes = false }
                            .font(.caption2)
                            .buttonStyle(.plain)
                            .pointingHandCursor()
                        Button("Save Notes") {
                            store.updateNotes(for: phrase.id, notes: tempNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : tempNotes)
                            isEditingNotes = false
                        }
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .buttonStyle(.borderedProminent)
                        .pointingHandCursor()
                        .controlSize(.mini)
                    }
                }
                .padding(.leading, 32)
                .padding(.top, 4)
            }

            if isBreakdownExpanded, let playlistID = store.activePlaylistID,
               let breakdown = store.phraseBreakdown(for: phrase.id, in: playlistID) {
                PhraseBreakdownEditor(
                    phrase: phrase,
                    workspacePlaylistID: playlistID,
                    breakdown: breakdown,
                    isPlaylistPlaying: isPlaylistPlaying
                )
            }
        }
        .padding(.vertical, 2)
        .help("Saved to PV: \(formattedHoverDateTime)")
        .task(id: phrase.sourceURL ?? "") {
            for url in phraseURLs where url.htIsYouTubeLink {
                store.fetchYouTubeTitle(for: url)
            }
        }
        .task(id: translationTaskKey) {
            autoTranslation = ""
            guard let target = autoTranslationTarget,
                  target != phrase.playbackSourceLanguage else { return }
            guard cachedAutoTranslation(target) == nil else { return }
            do {
                let translated = try await TranslatorService.shared.translate(
                    text: phrase.hanzi,
                    from: phrase.playbackSourceLanguage,
                    to: target
                )
                guard !Task.isCancelled, !translated.isEmpty else { return }
                store.saveGeneratedTranslation(
                    translated,
                    for: phrase.id,
                    languageCode: target,
                    sourceText: phrase.hanzi,
                    sourceLanguage: phrase.playbackSourceLanguage
                )
                autoTranslation = translated
            } catch {
                // A missing language pack simply leaves the row's line empty.
            }
        }
    }
}

private struct PhraseBreakdownEditor: View {
    let phrase: SavedPhrase
    let workspacePlaylistID: UUID
    let breakdown: PhraseBreakdown
    let isPlaylistPlaying: Bool

    @ObservedObject private var store = PhraseStore.shared
    @State private var destinationPlaylistID: UUID
    @State private var showingDuplicatePlaylistAlert = false
    @State private var duplicatePlaylistName = ""

    init(phrase: SavedPhrase, workspacePlaylistID: UUID, breakdown: PhraseBreakdown, isPlaylistPlaying: Bool) {
        self.phrase = phrase
        self.workspacePlaylistID = workspacePlaylistID
        self.breakdown = breakdown
        self.isPlaylistPlaying = isPlaylistPlaying
        _destinationPlaylistID = State(initialValue: workspacePlaylistID)
    }

    private var workspacePlaylistName: String {
        store.playlists.first(where: { $0.id == workspacePlaylistID })?.name ?? "Current playlist"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Custom audio sequence", systemImage: "waveform.path")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Source: \(phrase.hanzi)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if breakdown.steps.isEmpty {
                Text("Choose a starting breakdown. You can then reorder, merge, edit and time each step.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Split by character") { replaceSteps(with: phrase.hanzi.map { String($0) }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) }
                    Button("Split into chunks") {
                        let chunks = AppleChineseTokenizer.shared.tokenize(phrase.hanzi)
                        replaceSteps(with: chunks.isEmpty ? phrase.hanzi.map { String($0) } : chunks)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isPlaylistPlaying)
            } else {
                ForEach(Array(breakdown.steps.enumerated()), id: \.element.id) { index, step in
                    BreakdownStepRow(
                        step: step,
                        index: index,
                        count: breakdown.steps.count,
                        isPlaylistPlaying: isPlaylistPlaying,
                        onTextChange: { text in updateStep(step.id) { $0.text = text } },
                        onPauseChange: { before, value in
                            updateStep(step.id) {
                                if before { $0.pauseBefore = value } else { $0.pauseAfter = value }
                            }
                        },
                        onMove: { offset in moveStep(at: index, by: offset) },
                        onMergeNext: { mergeStep(at: index) },
                        onDelete: { removeStep(step.id) }
                    )
                }

                HStack(spacing: 8) {
                    Button {
                        var steps = breakdown.steps
                        steps.append(PhraseBreakdownStep(text: phrase.hanzi))
                        save(steps)
                    } label: {
                        Label("Add full phrase", systemImage: "plus")
                    }
                    .help("Add the source phrase as another playable step")

                    Button {
                        var steps = breakdown.steps
                        steps.append(PhraseBreakdownStep(text: ""))
                        save(steps)
                    } label: {
                        Label("Add custom chunk", systemImage: "text.cursor")
                    }
                    .help("Add a new chunk and edit its text")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isPlaylistPlaying)
            }

            Divider()

            HStack(spacing: 8) {
                Label("Saved in \(workspacePlaylistName)", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Save as new playlist…") {
                    duplicatePlaylistName = "\(workspacePlaylistName) Copy"
                    showingDuplicatePlaylistAlert = true
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isPlaylistPlaying)
            }

            HStack(spacing: 8) {
                Picker("Copy phrase to", selection: $destinationPlaylistID) {
                    ForEach(store.playlists) { playlist in
                        Text(playlist.name).tag(playlist.id)
                    }
                }
                .frame(maxWidth: 220)
                .disabled(isPlaylistPlaying || store.playlists.isEmpty)

                Button("Copy phrase sequence") {
                    store.copyPhraseBreakdown(
                        for: phrase.id,
                        from: workspacePlaylistID,
                        to: destinationPlaylistID
                    )
                    store.activePlaylistID = destinationPlaylistID
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isPlaylistPlaying || destinationPlaylistID == workspacePlaylistID || !store.playlists.contains(where: { $0.id == destinationPlaylistID }))
                .help("Copy this phrase and its breakdown into another existing playlist")
            }
        }
        .padding(10)
        .padding(.leading, 34)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.07)))
        .onChange(of: workspacePlaylistID) { _, newValue in
            destinationPlaylistID = newValue
        }
        .alert("Save playlist as new", isPresented: $showingDuplicatePlaylistAlert) {
            TextField("Playlist name", text: $duplicatePlaylistName)
            Button("Cancel", role: .cancel) { }
            Button("Create") {
                if let copy = store.duplicatePlaylist(id: workspacePlaylistID, name: duplicatePlaylistName) {
                    destinationPlaylistID = copy.id
                }
            }
        } message: {
            Text("The new playlist will keep the current phrase order and breakdowns.")
        }
    }

    private func replaceSteps(with texts: [String]) {
        save(texts.map { PhraseBreakdownStep(text: $0) })
    }

    private func save(_ steps: [PhraseBreakdownStep]) {
        store.setPhraseBreakdown(PhraseBreakdown(steps: steps), for: phrase.id, in: workspacePlaylistID)
    }

    private func updateStep(_ id: UUID, _ update: (inout PhraseBreakdownStep) -> Void) {
        var steps = breakdown.steps
        guard let index = steps.firstIndex(where: { $0.id == id }) else { return }
        update(&steps[index])
        save(steps)
    }

    private func moveStep(at index: Int, by offset: Int) {
        var steps = breakdown.steps
        let destination = index + offset
        guard steps.indices.contains(index), steps.indices.contains(destination) else { return }
        steps.swapAt(index, destination)
        save(steps)
    }

    private func mergeStep(at index: Int) {
        var steps = breakdown.steps
        guard steps.indices.contains(index), steps.indices.contains(index + 1) else { return }
        steps[index].text += steps[index + 1].text
        steps[index].pauseAfter = steps[index + 1].pauseAfter
        steps.remove(at: index + 1)
        save(steps)
    }

    private func removeStep(_ id: UUID) {
        save(breakdown.steps.filter { $0.id != id })
    }
}

private struct BreakdownStepRow: View {
    let step: PhraseBreakdownStep
    let index: Int
    let count: Int
    let isPlaylistPlaying: Bool
    let onTextChange: (String) -> Void
    let onPauseChange: (Bool, Double) -> Void
    let onMove: (Int) -> Void
    let onMergeNext: () -> Void
    let onDelete: () -> Void

    @State private var isPausePopoverPresented = false

    var body: some View {
        HStack(spacing: 6) {
            Text("\(index + 1)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 20)

            VStack(spacing: 0) {
                Button { onMove(-1) } label: { Image(systemName: "chevron.up") }
                    .disabled(index == 0 || isPlaylistPlaying)
                Button { onMove(1) } label: { Image(systemName: "chevron.down") }
                    .disabled(index == count - 1 || isPlaylistPlaying)
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .foregroundStyle(Color.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                TextField("Hanzi chunk", text: Binding(get: { step.text }, set: onTextChange))
                    .font(.title3.weight(.medium))
                    .textFieldStyle(.plain)
                    .disabled(isPlaylistPlaying)
                HStack(spacing: 6) {
                    Text(step.text.pinyin)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if step.pauseBefore > 0 || step.pauseAfter > 0 {
                        pauseBadge("Before", seconds: step.pauseBefore)
                        pauseBadge("After", seconds: step.pauseAfter)
                    }
                }
            }

            Spacer(minLength: 4)

            Button {
                isPausePopoverPresented.toggle()
            } label: {
                Image(systemName: "clock")
                    .padding(4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .help("Pause before: \(step.pauseBefore, specifier: "%.1f") s · after: \(step.pauseAfter, specifier: "%.1f") s")
            .disabled(isPlaylistPlaying)
            .popover(isPresented: $isPausePopoverPresented) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Pauses for \(step.text.isEmpty ? "this chunk" : step.text)")
                        .font(.headline)
                    Stepper(value: Binding(get: { step.pauseBefore }, set: { onPauseChange(true, $0) }), in: 0...10, step: 0.1) {
                        Text("Before: \(step.pauseBefore, specifier: "%.1f") s")
                    }
                    Stepper(value: Binding(get: { step.pauseAfter }, set: { onPauseChange(false, $0) }), in: 0...10, step: 0.1) {
                        Text("After: \(step.pauseAfter, specifier: "%.1f") s")
                    }
                }
                .padding(14)
                .frame(width: 230)
            }

            Button(action: onMergeNext) {
                Image(systemName: "arrow.down.to.line")
                    .padding(4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .help("Merge this chunk with the next one")
            .disabled(index == count - 1 || isPlaylistPlaying)

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .padding(4)
                    .contentShape(Rectangle())
                    .foregroundStyle(.red.opacity(0.8))
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .disabled(isPlaylistPlaying)
        }
        .padding(.vertical, 3)
    }

    private func pauseBadge(_ label: String, seconds: Double) -> some View {
        let hasPause = seconds > 0
        return Text("\(label) \(seconds, specifier: "%.1f")s")
            .font(.caption2.monospacedDigit().weight(hasPause ? .semibold : .regular))
            .foregroundStyle(hasPause ? Color.orange : Color.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                Capsule().fill(hasPause ? Color.orange.opacity(0.12) : Color.secondary.opacity(0.08))
            )
            .help("Pause \(label.lowercased()): \(seconds, specifier: "%.1f") seconds")
    }
}

// MARK: - Playlist Manager Popover View
