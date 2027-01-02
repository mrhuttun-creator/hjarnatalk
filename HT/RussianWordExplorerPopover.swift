import SwiftUI
import AVFoundation

/// The Russian counterpart to `ChineseDriftPopover`. The top half explains the
/// clicked word's morphology (regular, rule-derived patterns); the bottom half
/// lists saved phrases that contain a form of the lemma and curated words that
/// share its root.
struct RussianWordExplorerPopover: View {
    let surface: String
    let morphology: RussianWordMorphology
    let areaBLanguage: String
    let sourceContext: String
    let groups: [RussianDriftGroup]
    let isLoading: Bool
    @ObservedObject var playbackSession: ExplorerPlaybackSession
    let onSpeak: (String, String, String?, Double, UUID?, @escaping () -> Void) -> Void
    let voiceIdentifierForLanguage: (String) -> String?
    let onChoose: (String) -> Void
    let onResize: (CGSize) -> Void

    @ObservedObject private var store = PhraseStore.shared
    @State private var selectedGroupIDs = Set<String>()
    @State private var selectionInitialized = false
    @State private var isPlaying = false
    @State private var isPaused = false
    @State private var playbackSequence: [RussianDriftSuggestion] = []
    @State private var playbackIndex = 0
    @State private var playbackRunID = UUID()
    @State private var activeSuggestionID: String?
    @State private var selectedResultID: String?
    @State private var resizeStartSize: CGSize?
    @State private var isMorphologyExpanded = true
    @State private var magnifyScale: CGFloat = 1
    @State private var magnifyAnchor: UnitPoint = .center
    @State private var isMagnifying = false
    @FocusState private var hasKeyboardFocus: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            morphologySection

            if !groups.isEmpty {
                HStack(spacing: 10) {
                    Button(action: toggleAllSections) {
                        Label {
                            Text("All sections")
                        } icon: {
                            Image(systemName: allSectionsSelectionSymbol)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(allSectionsHelp)
                    .disabled(isPlaying || isPaused)

                    Spacer(minLength: 0)

                    if isPlaying {
                        Button(action: pausePlayback) {
                            Label("Pause", systemImage: "pause.fill")
                        }
                        .buttonStyle(.bordered)
                        Button(action: stopPlayback) {
                            Image(systemName: "stop.fill")
                        }
                        .buttonStyle(.bordered)
                        .help("Stop playback")
                    } else if isPaused {
                        Button(action: resumePlayback) {
                            Label("Resume", systemImage: "play.fill")
                        }
                        .buttonStyle(.bordered)
                        Button(action: stopPlayback) {
                            Image(systemName: "stop.fill")
                        }
                        .buttonStyle(.bordered)
                        .help("Stop playback")
                    } else {
                        Button(action: { play(selectedSuggestions) }) {
                            Label("Play selected · \(selectedSuggestions.count)", systemImage: "play.fill")
                        }
                        .buttonStyle(.bordered)
                        .disabled(selectedSuggestions.isEmpty)
                    }
                }
                .font(.caption)
            }

            if isLoading {
                ProgressView("Looking for related words…")
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else if groups.isEmpty {
                Text("No local matches for this word yet.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
            } else {
                ScrollViewReader { scrollProxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(groups) { group in
                                groupView(group)
                            }
                        }
                        .padding(.trailing, 18)
                        .padding(.bottom, 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: .infinity)
                    .focusable()
                    .focused($hasKeyboardFocus)
                    .focusEffectDisabled()
                    .onKeyPress(.return) { chooseKeyboardSelection() }
                    .onAppear { hasKeyboardFocus = true }
                    .onChange(of: selectedResultID) { _, resultID in
                        guard let resultID else { return }
                        withAnimation(.easeInOut(duration: 0.15)) {
                            scrollProxy.scrollTo(resultID, anchor: .center)
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(
            width: max(320, playbackSession.popoverSize.width - 24),
            height: max(136, playbackSession.popoverSize.height - 24),
            alignment: .topLeading
        )
        .overlay(alignment: .bottomTrailing) {
            resizeHandle
                .padding(.trailing, 3)
                .padding(.bottom, 2)
        }
        // Temporary magnifier, matching the Hanzi Explorer: pinch out to
        // enlarge the explorer around the pinch point, release to spring
        // back. Nothing is stored, so the popover keeps its normal size
        // once the fingers lift.
        .scaleEffect(magnifyScale, anchor: magnifyAnchor)
        .clipped()
        .simultaneousGesture(
            MagnifyGesture(minimumScaleDelta: 0.01)
                .onChanged { value in
                    if !isMagnifying {
                        isMagnifying = true
                        magnifyAnchor = value.startAnchor
                    }
                    magnifyScale = min(max(value.magnification, 1), 2.5)
                }
                .onEnded { _ in
                    isMagnifying = false
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.8)) {
                        magnifyScale = 1
                    }
                }
        )
        .help("Use Up and Down to browse results. Press Return or click to select one.")
        .onAppear {
            selectAllSectionsIfNeeded()
            selectFirstResultIfNeeded()
            HTExplorerKeyboardRouter.activate(playbackSession.id)
        }
        .onReceive(NotificationCenter.default.publisher(for: .htExplorerArrowNavigation)) { notification in
            guard let sessionID = notification.object as? UUID,
                  sessionID == playbackSession.id,
                  let offset = notification.userInfo?["offset"] as? Int else { return }
            _ = moveKeyboardSelection(by: offset)
        }
        .onChange(of: groupSelectionKey) { _, _ in
            selectedGroupIDs = Set(groups.map(\.id))
            selectionInitialized = true
        }
        .onChange(of: selectableResultKey) { _, resultIDs in
            if let selectedResultID, resultIDs.contains(selectedResultID) { return }
            selectedResultID = resultIDs.first
        }
        .onDisappear {
            HTExplorerKeyboardRouter.deactivate(playbackSession.id)
            stopPlayback()
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Explore")
                .foregroundStyle(.secondary)
            Text(surface)
                .font(.title3.weight(.semibold))
            Text(morphology.wordClass.englishName)
                .font(.caption)
                .foregroundStyle(.secondary)
            if morphology.lemma.lowercased() != surface.lowercased() {
                Text("· \(morphology.lemma)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Button {
                stopPlayback()
                onSpeak(surface, "ru", voiceIdentifierForLanguage("ru"), store.speechRate, nil, {})
            } label: {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Speak \(surface)")

            Button {
                let prompt = HTGoogleAI.explainRussianWord(
                    surface,
                    lemma: morphology.lemma,
                    caseName: morphology.endingExplanation,
                    context: sourceContext,
                    targetLanguageCode: areaBLanguage
                )
                HTGoogleAI.open(prompt: prompt)
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Explain \(surface) with Google AI")
        }
    }

    // MARK: - Morphology

    private var morphologySection: some View {
        DisclosureGroup(isExpanded: $isMorphologyExpanded) {
            VStack(alignment: .leading, spacing: 8) {
                summaryLine
                stemEndingLine

                if let prefix = morphology.prefix {
                    Text("Prefix \(prefix.prefix)- · \(prefix.meaning) · base \(prefix.remainder)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let aspect = morphology.aspect {
                    Text("Aspect: \(aspect)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if morphology.tables.isEmpty {
                    Text("No local inflection table for this word. Ask Google for the full paradigm.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(morphology.tables) { table in
                                tableSection(table)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 200)
                }

                ForEach(morphology.caveats, id: \.self) { caveat in
                    Text("• \(caveat)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text("Local rules only · regular pattern · not dictionary-verified")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Label("Morphology", systemImage: "textformat.abc")
                .font(.caption.weight(.semibold))
        }
    }

    private var summaryLine: some View {
        HStack(spacing: 8) {
            Text("Lemma: \(morphology.lemma)")
                .font(.caption)
            if let gender = morphology.gender {
                Text("· \(gender.englishName)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var stemEndingLine: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 0) {
                Text(morphology.stem.isEmpty ? morphology.surface : morphology.stem)
                    .font(.system(size: 18, weight: .semibold))
                if morphology.ending.isEmpty {
                    Text("  (zero ending)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(morphology.ending)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.orange)
                }
                Spacer(minLength: 0)
            }
            Text(morphology.endingExplanation)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func tableSection(_ table: RussianMorphologyTable) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(table.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ForEach(table.forms) { form in
                let isHighlighted = table.highlightedLabels.contains(form.label)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(form.label)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(width: 92, alignment: .leading)
                    Text(form.word)
                        .font(.system(size: 14, weight: isHighlighted ? .semibold : .regular))
                        .foregroundStyle(isHighlighted ? Color.orange : Color.primary)
                    if isHighlighted, let annotation = form.annotation {
                        Text(annotation)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 1)
                .padding(.horizontal, 4)
                .background {
                    if isHighlighted {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.orange.opacity(0.10))
                    }
                }
            }

            if let note = table.note {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: - Groups

    private func groupView(_ group: RussianDriftGroup) -> some View {
        LazyVStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Toggle(group.title, isOn: selectionBinding(for: group))
                    .toggleStyle(.checkbox)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .disabled(isPlaying || isPaused)

                Spacer(minLength: 0)

                Button {
                    let isThisSectionPlaying = isPlaying && playbackSequence.map(\.id) == expandedIDs(for: group)
                    if isThisSectionPlaying {
                        stopPlayback()
                    } else {
                        play(group.suggestions)
                    }
                } label: {
                    Image(systemName: isPlaying && playbackSequence.map(\.id) == expandedIDs(for: group)
                          ? "stop.fill" : "play.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isPlaying && playbackSequence.map(\.id) == expandedIDs(for: group)
                      ? "Stop this section" : "Play this section")
            }
            .padding(.top, 2)

            ForEach(group.suggestions) { suggestion in
                let resultID = "\(group.id)|\(suggestion.id)"
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Button {
                        onChoose(suggestion.word)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(suggestion.word)
                                .font(.system(size: 16, weight: .medium))
                            if let gloss = suggestion.gloss, !gloss.isEmpty {
                                Text(gloss)
                                    .font(.caption)
                                    .foregroundStyle(.primary.opacity(0.8))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .id(resultID)
                    .background {
                        if selectedResultID == resultID {
                            RoundedRectangle(cornerRadius: 5)
                                .fill(Color.accentColor.opacity(0.12))
                        }
                    }

                    Button {
                        stopPlayback()
                        onSpeak(suggestion.word, "ru", voiceIdentifierForLanguage("ru"), store.speechRate, nil, {})
                    } label: {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Speak \(suggestion.word)")

                    Button {
                        let prompt = HTGoogleAI.explainRussianWord(
                            suggestion.word,
                            lemma: nil,
                            caseName: nil,
                            context: sourceContext,
                            targetLanguageCode: areaBLanguage
                        )
                        HTGoogleAI.open(prompt: prompt)
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Explain \(suggestion.word) with Google AI")
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    if activeSuggestionID == suggestion.id {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color.accentColor.opacity(0.18))
                    }
                }
            }
        }
    }

    // MARK: - Resize

    private var resizeHandle: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.tertiary)
            .padding(5)
            .contentShape(Rectangle())
            .help("Drag to resize Explore")
            .accessibilityLabel("Resize Explore panel")
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        let startSize = resizeStartSize ?? playbackSession.popoverSize
                        if resizeStartSize == nil {
                            resizeStartSize = startSize
                        }
                        onResize(CGSize(
                            width: startSize.width + value.translation.width,
                            height: startSize.height + value.translation.height
                        ))
                    }
                    .onEnded { _ in
                        resizeStartSize = nil
                    }
            )
    }

    // MARK: - Selection

    private var groupSelectionKey: [String] {
        groups.map { group in
            "\(group.id)|\(group.suggestions.map(\.id).joined(separator: ";"))"
        }
    }

    private var selectableResults: [ExplorerSelectableResult] {
        groups.flatMap { group in
            group.suggestions.map { suggestion in
                ExplorerSelectableResult(
                    id: "\(group.id)|\(suggestion.id)",
                    suggestionID: suggestion.id,
                    text: suggestion.word
                )
            }
        }
    }

    private var selectableResultKey: [String] {
        selectableResults.map(\.id)
    }

    private func selectFirstResultIfNeeded() {
        guard selectedResultID == nil else { return }
        selectedResultID = selectableResults.first?.id
    }

    private func moveKeyboardSelection(by offset: Int) -> Bool {
        guard !isPlaying, !selectableResults.isEmpty else { return false }

        let currentIndex = selectableResults.firstIndex { $0.id == selectedResultID }
        let startIndex = currentIndex ?? (offset > 0 ? -1 : selectableResults.count)
        let nextIndex = min(max(startIndex + offset, 0), selectableResults.count - 1)
        let result = selectableResults[nextIndex]
        selectedResultID = result.id
        activeSuggestionID = result.suggestionID
        return true
    }

    private func chooseKeyboardSelection() -> KeyPress.Result {
        guard let result = selectableResults.first(where: { $0.id == selectedResultID }) else {
            return .ignored
        }
        onChoose(result.text)
        return .handled
    }

    private func selectAllSectionsIfNeeded() {
        guard !selectionInitialized, !groups.isEmpty else { return }
        selectedGroupIDs = Set(groups.map(\.id))
        selectionInitialized = true
    }

    private var selectedGroupCount: Int {
        groups.filter { selectedGroupIDs.contains($0.id) }.count
    }

    private var allSectionsSelectionSymbol: String {
        if !groups.isEmpty && selectedGroupCount == groups.count { return "checkmark.square.fill" }
        if selectedGroupCount > 0 { return "minus.square.fill" }
        return "square"
    }

    private var allSectionsHelp: String {
        if !groups.isEmpty && selectedGroupCount == groups.count {
            return "All sections selected. Click to clear the selection."
        }
        if selectedGroupCount > 0 {
            return "Some sections selected. Click to select all sections."
        }
        return "No sections selected. Click to select all sections."
    }

    private func toggleAllSections() {
        if !groups.isEmpty && selectedGroupCount == groups.count {
            selectedGroupIDs = []
        } else {
            selectedGroupIDs = Set(groups.map(\.id))
        }
    }

    private var selectedSuggestions: [RussianDriftSuggestion] {
        uniqueSuggestions(from: groups.filter { selectedGroupIDs.contains($0.id) }.flatMap(\.suggestions))
    }

    private func selectionBinding(for group: RussianDriftGroup) -> Binding<Bool> {
        Binding(
            get: { selectedGroupIDs.contains(group.id) },
            set: { isSelected in
                if isSelected {
                    selectedGroupIDs.insert(group.id)
                } else {
                    selectedGroupIDs.remove(group.id)
                }
            }
        )
    }

    private func uniqueSuggestions(from suggestions: [RussianDriftSuggestion]) -> [RussianDriftSuggestion] {
        var seen = Set<String>()
        return suggestions.filter { seen.insert($0.word).inserted }
    }

    /// The expanded-by-repeat ids for one group, used to tell whether that
    /// group is the one currently playing.
    private func expandedIDs(for group: RussianDriftGroup) -> [String] {
        let repeatCount = max(1, min(store.phraseRepeatCount, 3))
        return uniqueSuggestions(from: group.suggestions).flatMap { suggestion in
            Array(repeating: suggestion.id, count: repeatCount)
        }
    }

    // MARK: - Playback

    private func play(_ suggestions: [RussianDriftSuggestion]) {
        stopPlayback()
        let queue = uniqueSuggestions(from: suggestions)
        guard !queue.isEmpty else { return }

        let repeatCount = max(1, min(store.phraseRepeatCount, 3))
        playbackSequence = queue.flatMap { suggestion in
            Array(repeating: suggestion, count: repeatCount)
        }
        playbackIndex = 0
        isPaused = false
        isPlaying = true
        playbackSession.begin()
        playbackRunID = UUID()
        speakNext(in: playbackRunID)
    }

    private func pausePlayback() {
        guard isPlaying else { return }
        playbackRunID = UUID()
        isPlaying = false
        isPaused = true
        playbackSession.stop()
        hasKeyboardFocus = true
    }

    private func resumePlayback() {
        guard isPaused, !playbackSequence.isEmpty else { return }
        isPaused = false
        isPlaying = true
        playbackSession.begin()
        playbackRunID = UUID()
        speakNext(in: playbackRunID)
    }

    private func speakNext(in runID: UUID) {
        guard isPlaying, playbackSession.isActive, playbackRunID == runID else { return }
        guard !playbackSequence.isEmpty else {
            stopPlayback()
            return
        }

        if playbackIndex >= playbackSequence.count { playbackIndex = 0 }

        let suggestion = playbackSequence[playbackIndex]
        activeSuggestionID = suggestion.id
        if let result = selectableResults.first(where: { $0.suggestionID == suggestion.id }) {
            selectedResultID = result.id
        }
        onSpeak(
            suggestion.word,
            "ru",
            voiceIdentifierForLanguage("ru"),
            store.speechRate,
            playbackSession.id
        ) {
            DispatchQueue.main.async {
                guard isPlaying, playbackSession.isActive, playbackRunID == runID else { return }
                playbackIndex += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    speakNext(in: runID)
                }
            }
        }
    }

    private func stopPlayback() {
        playbackRunID = UUID()
        isPlaying = false
        isPaused = false
        playbackSequence = []
        playbackIndex = 0
        activeSuggestionID = nil
        playbackSession.stop()
        hasKeyboardFocus = true
    }
}
