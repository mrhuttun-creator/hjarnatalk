import SwiftUI
import AppKit
import AVFoundation

/// Area C's character train. Five real dictionary words, each one handing a
/// character on to the next. The chain is built locally by
/// ChineseDriftService.train — no AI, no hand-written links.
struct ChineseTrainView: View {

    @ObservedObject var model: HTModel
    let refreshToken: Int

    @State private var links: [ChineseTrainLink] = []
    @State private var translations: [String: [String: String]] = [:]
    @State private var isLoading = false
    @State private var offset = 0
    @State private var linkLimit = 5
    @State private var lastSeed = ""
    @State private var lastSource: ChineseTrainSource?
    @State private var lastTheme: String?
    @State private var lastRefreshToken: Int?
    @State private var explorerTarget: TrainExplorerTarget?
    @State private var source: ChineseTrainSource = .dictionary
    @State private var trainTheme: String? = nil
    @State private var highlights: [String: AttributedString] = [:]
    @State private var magnifyScale: CGFloat = 1
    @State private var magnifyAnchor: UnitPoint = .center
    @State private var isMagnifying = false
    @State private var isTrainPlaying = false
    @State private var isTrainPaused = false
    @State private var trainPlaybackTask: Task<Void, Never>?
    @State private var trainPlaybackRunID = UUID()
    @State private var trainPlaybackIndex = 0
    @State private var playingLinkID: UUID?
    @State private var lastRandomChineseVoiceID: String?
    @State private var savedPlaylistFeedback: String?

    private let cardMinHeight: CGFloat = 146

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(alignment: .leading, spacing: 2) {
                sourcePicker
                HStack(spacing: 8) {
                    if source != .vault {
                        themePicker
                    }
                    Spacer(minLength: 0)
                    trainPlaybackControls
                }
                content
            }
            if isLoading, !links.isEmpty {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
                    .padding(8)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: chainKey) { await rebuild() }
        .task(id: translationKey) { await loadTranslations() }
        .popover(item: $explorerTarget, arrowEdge: .bottom) { target in
            TrainExplorerContent(
                target: target,
                model: model,
                onClose: { explorerTarget = nil }
            )
        }
        .onDisappear { stopTrainPlayback() }
    }

    private var sourcePicker: some View {
        Picker("Train source", selection: $source) {
            ForEach(ChineseTrainSource.allCases) { source in
                Text(source.title).tag(source)
            }
        }
        .pickerStyle(.segmented)
        .controlSize(.mini)
        .labelsHidden()
        .fixedSize()
        .padding(.horizontal, 8)
        .padding(.top, 2)
        .help("Walk through dictionary words, or resurface phrases you saved")
    }

    private var themePicker: some View {
        Picker("Train theme", selection: $trainTheme) {
            Text("Any").tag(nil as String?)
            ForEach(TrainThemes.order, id: \.self) { theme in
                Text(TrainThemes.titles[theme] ?? theme).tag(Optional(theme))
            }
        }
        .pickerStyle(.segmented)
        .controlSize(.mini)
        .labelsHidden()
        .fixedSize()
        .padding(.horizontal, 8)
        .help("Steer dictionary train words toward a theme (Travel, Food, Daily, Study). Any leaves the usual HSK/popularity ranking unchanged")
    }

    private var trainPlaybackControls: some View {
        HStack(spacing: 6) {
            if let savedPlaylistFeedback {
                Text(savedPlaylistFeedback)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Button { toggleTrainPlayback() } label: {
                HStack(spacing: 3) {
                    Image(systemName: isTrainPlaying ? "pause.fill" : "play.fill")
                    Text(isTrainPlaying ? "Pause" : (isTrainPaused ? "Resume" : "Play"))
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .disabled(links.isEmpty)
            .help("Play this train in order, using the Phrase Vault Before/After, repeat, Pimsleur and voice settings")

            Button { saveTrainAsPlaylist() } label: {
                HStack(spacing: 3) {
                    Image(systemName: "bookmark")
                    Text("Save playlist")
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.mini)
            .disabled(links.isEmpty)
            .help("Save this train's phrases to Phrase Vault as a new playlist")
        }
        .padding(.trailing, 8)
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if seedText.isEmpty, source == .dictionary {
            placeholder("Add a Chinese phrase in Area A or B to start a train.")
        } else if links.isEmpty {
            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if source == .vault {
                placeholder("Save a Chinese phrase to the vault to start a train.")
            } else {
                placeholder("No links found from this phrase.")
            }
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(Array(links.enumerated()), id: \.element.id) { index, link in
                        if index > 0 {
                            bridgeView(link)
                        }
                        card(link, outgoing: outgoingCharacter(at: index))
                    }
                    if links.count < 12 {
                        extendCard
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .scaleEffect(magnifyScale, anchor: magnifyAnchor)
            .clipped()
            .simultaneousGesture(trainMagnifyGesture)
            .help("Pinch to magnify the train, release to return")
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Cards

    private func card(_ link: ChineseTrainLink, outgoing: String?) -> some View {
        let isVault = link.source == .vault
        let isSentence = link.source == .sentences
        let wideCard = isVault || isSentence

        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                wordText(link, outgoing: outgoing)
                    .font(.system(
                        size: max(wideCard ? 17 : 20, model.areaCFontSize + (wideCard ? 4 : 8)),
                        weight: .semibold
                    ))
                    .lineLimit(wideCard ? 2 : 1)
                    .minimumScaleFactor(0.65)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)

                Button {
                    speak(link)
                } label: {
                    Image(systemName: "speaker.wave.2")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help("Speak \(link.word)")
            }

            Text(link.pinyin)
                .font(.system(size: max(9, model.areaCFontSize * (wideCard ? 0.64 : 0.72))))
                .foregroundStyle(.secondary)
                .lineLimit(wideCard ? 2 : 1)

            VStack(alignment: .leading, spacing: 1) {
                if !link.gloss.isEmpty {
                    translationText(link, line: "primary", fallback: link.gloss)
                        .font(.system(size: max(9, model.areaCFontSize * 0.66)))
                        .lineLimit(wideCard ? 3 : 2)
                }
                ForEach(["fi", "ru"], id: \.self) { language in
                    if let translated = translatedGloss(for: link.word, language: language),
                       translated != link.gloss {
                        translationText(link, line: language, fallback: translated)
                            .font(.system(size: max(9, model.areaCFontSize * 0.60)))
                            .lineLimit(2)
                    }
                }
            }

            if isVault {
                if let badge = link.naturalnessBadge, !badge.isEmpty {
                    Text(badge)
                        .font(.system(size: max(8, model.areaCFontSize * 0.52), weight: .medium))
                        .foregroundStyle(badgeColor(badge))
                        .lineLimit(1)
                }
                if let note = link.note, !note.isEmpty {
                    Text(note)
                        .font(.system(size: max(8, model.areaCFontSize * 0.52)))
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 0)

            HStack(spacing: 7) {
                iconButton("magnifyingglass", help: "Explore \(link.word)") {
                    explorerTarget = TrainExplorerTarget(anchor: link.word, pinyin: link.pinyin)
                }
                iconButton("arrow.up.right.square", help: "Explain \(link.word) with Google AI") {
                    openGoogle(link)
                }
                Spacer(minLength: 0)
                if isVault, let date = link.dateAdded {
                    Text(date, format: .dateTime.year().month(.abbreviated))
                        .font(.system(size: 8))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
        }
        .textSelection(.enabled)
        .padding(8)
        .frame(width: cardWidth(for: link), alignment: .leading)
        .frame(minHeight: cardMinHeight, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 9)
                .fill(playingLinkID == link.id ? Color.accentColor.opacity(0.12) : Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(Color.secondary.opacity(0.28))
        )
        .contentShape(RoundedRectangle(cornerRadius: 9))
        .contextMenu {
            Button("Speak") { speak(link) }
            Button("Explore \(link.word)") {
                explorerTarget = TrainExplorerTarget(anchor: link.word, pinyin: link.pinyin)
            }
            Button("Explain with Google AI") { openGoogle(link) }
            Divider()
            Button(wideCard ? "Copy phrase" : "Copy word") { copyToPasteboard(link.word) }
            if !link.gloss.isEmpty {
                Button("Copy translation") { copyToPasteboard(link.gloss) }
            }
            if !isVault {
                Button("Save to Phrase Vault") { save(link) }
            }
        }
        .help("\(link.word) — click the speaker to hear it, drag to select text")
    }

    private func cardWidth(for link: ChineseTrainLink) -> CGFloat {
        (link.source == .vault || link.source == .sentences) ? 178 : 132
    }

    private func translationText(
        _ link: ChineseTrainLink,
        line: String,
        fallback: String
    ) -> Text {
        if let highlighted = highlights["\(link.word)|\(line)"] {
            return Text(highlighted)
        }
        var plain = AttributedString(fallback)
        plain.foregroundColor = line == "primary"
            ? Color.secondary
            : Color(nsColor: .tertiaryLabelColor)
        return Text(plain)
    }

    private func badgeColor(_ badge: String) -> Color {
        switch badge.lowercased() {
        case "natural chinese": return .green
        case "plausible chinese": return .orange
        default: return .secondary
        }
    }

    private func bridgeView(_ link: ChineseTrainLink) -> some View {
        VStack(spacing: 1) {
            if let bridge = link.bridge, !bridge.isEmpty {
                Text(bridge)
                    .font(.system(size: max(15, model.areaCFontSize * 0.95), weight: .semibold))
                    .foregroundStyle(.tint)
                    .lineLimit(1)
                if let pinyin = link.bridgePinyin, !pinyin.isEmpty {
                    Text(pinyin)
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let gloss = link.bridgeGloss, !gloss.isEmpty {
                    Text(gloss)
                        .font(.system(size: 8))
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .frame(width: 48)
                }
            }
            Image(systemName: "arrow.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 2)
        }
        .frame(width: 52)
        .padding(.top, 24)
    }

    private var extendCard: some View {
        Button {
            linkLimit = min(linkLimit + 1, 12)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .medium))
                Text("more")
                    .font(.system(size: 9))
            }
            .foregroundStyle(.secondary)
            .frame(width: 46, height: cardMinHeight)
            .background(
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(
                        Color.secondary.opacity(0.35),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .help("Add one more link to the train")
        .padding(.top, 0)
    }

    private func iconButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .help(help)
    }

    private func wordText(_ link: ChineseTrainLink, outgoing: String?) -> Text {
        var result = Text("")
        for character in link.word {
            var part = Text(String(character)).foregroundColor(.teal)
            if let outgoing, String(character) == outgoing {
                part = part.foregroundColor(.accentColor).underline()
            }
            result = result + part
        }
        return result
    }

    // MARK: - State keys

    private var seedText: String {
        if model.areaA.containsChineseCharacters { return model.areaA }
        if model.areaB.containsChineseCharacters { return model.areaB }
        return ""
    }

    private var chainKey: String {
        "\(source.rawValue)|\(seedText)|\(refreshToken)|\(linkLimit)|\(trainTheme ?? "")"
    }

    private var translationLanguages: [String] {
        ["fi", "ru"].filter { model.selectedAnalysisLanguages.contains($0) }
    }

    private var translationKey: String {
        let linkKey = links.map { link in
            "\(link.word)|\(link.gloss)|\(link.bridge ?? "")|\(link.bridgeGloss ?? "")|\(link.translationLanguage ?? "")"
        }.joined(separator: "~")
        return linkKey + "#" + translationLanguages.joined(separator: ",")
    }

    private func outgoingCharacter(at index: Int) -> String? {
        guard index + 1 < links.count else { return nil }
        return links[index + 1].bridge
    }

    /// Temporary magnifier, matching the Hanzi Explorer: pinching enlarges the
    /// train around the pinch point, releasing springs it back to normal size.
    /// Nothing is stored, so the cards return to their layout size.
    private var trainMagnifyGesture: some Gesture {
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
    }

    // MARK: - Work

    private func rebuild() async {
        let text = seedText

        if source != lastSource {
            lastSource = source
            links = []
            offset = 0
        }
        if trainTheme != lastTheme {
            lastTheme = trainTheme
            links = []
            offset = 0
        }
        if text != lastSeed {
            lastSeed = text
            offset = 0
        }
        if let lastRefreshToken {
            if refreshToken != lastRefreshToken {
                offset += 1
            }
        }
        lastRefreshToken = refreshToken

        if source == .dictionary, text.isEmpty {
            links = []
            isLoading = false
            return
        }

        isLoading = true

        if source == .dictionary {
            // Keystrokes should not rebuild the chain on every character.
            try? await Task.sleep(for: .milliseconds(240))
            guard !Task.isCancelled else { return }
        }

        let built: [ChineseTrainLink]
        switch source {
        case .dictionary:
            built = await ChineseDriftService.shared.train(
                from: text,
                limit: linkLimit,
                offset: offset,
                theme: trainTheme
            )
        case .sentences:
            built = await ChineseSentenceTrainService.train(
                theme: trainTheme,
                seedText: text,
                limit: linkLimit,
                offset: offset
            )
        case .vault:
            built = await ChineseVaultTrainService.train(
                from: text,
                limit: linkLimit,
                offset: offset,
                targetLanguage: model.targetLanguage
            )
        }
        guard !Task.isCancelled else { return }

        links = built
        isLoading = false
    }

    // MARK: - Train playback and Phrase Vault playlist export

    private func toggleTrainPlayback() {
        if isTrainPlaying {
            trainPlaybackTask?.cancel()
            trainPlaybackTask = nil
            isTrainPlaying = false
            isTrainPaused = true
            playingLinkID = nil
            SpeechSynthesisService.shared.stopCurrentPlayback()
            return
        }
        startTrainPlayback(from: isTrainPaused ? trainPlaybackIndex : 0)
    }

    private func stopTrainPlayback() {
        trainPlaybackTask?.cancel()
        trainPlaybackTask = nil
        isTrainPlaying = false
        isTrainPaused = false
        trainPlaybackIndex = 0
        playingLinkID = nil
        SpeechSynthesisService.shared.stopCurrentPlayback()
    }

    /// Plays the current train snapshot like a Phrase Vault playlist:
    /// Before/After translations, Pimsleur chunks, and repeat counts are
    /// captured from PhraseStore settings at press time, then cycled.
    private func startTrainPlayback(from initialIndex: Int) {
        let snapshot = links
        guard !snapshot.isEmpty else { return }

        trainPlaybackTask?.cancel()
        SpeechSynthesisService.shared.stopCurrentPlayback()

        let store = PhraseStore.shared
        let playBefore = store.translationBeforeEnabled
        let playAfter = store.translationAfterEnabled
        let repeatCount = max(1, store.phraseRepeatCount)
        let usePimsleur = store.pimsleurModeEnabled
        let randomizeChinese = store.voiceMode == "Random"
        let rate = model.speechRate

        trainPlaybackIndex = snapshot.indices.contains(initialIndex) ? initialIndex : 0
        let runID = UUID()
        trainPlaybackRunID = runID
        isTrainPlaying = true
        isTrainPaused = false

        trainPlaybackTask = Task { @MainActor in
            defer {
                if trainPlaybackRunID == runID && !isTrainPaused {
                    isTrainPlaying = false
                    playingLinkID = nil
                }
            }

            var index = trainPlaybackIndex
            while !Task.isCancelled {
                while index < snapshot.count {
                    if Task.isCancelled { break }
                    trainPlaybackIndex = index
                    let link = snapshot[index]
                    playingLinkID = link.id

                    let translations = await resolveTrainPlaybackTranslations(for: link)
                    if Task.isCancelled { break }

                    func speak(_ text: String, language: String) async {
                        await speakTrainText(
                            text,
                            language: language,
                            voiceIdentifier: trainVoiceIdentifier(for: language, randomizeChinese: randomizeChinese),
                            rate: rate
                        )
                    }
                    func speakTranslations() async {
                        for (translationIndex, translation) in translations.enumerated() {
                            if Task.isCancelled { break }
                            await speak(translation.text, language: translation.language)
                            if Task.isCancelled { break }
                            let hasFollowing = translations.dropFirst(translationIndex + 1).contains {
                                !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            }
                            if hasFollowing {
                                try? await Task.sleep(for: .milliseconds(400))
                            }
                        }
                    }
                    func speakChineseRepeated() async {
                        for repetition in 0..<repeatCount {
                            if Task.isCancelled { break }
                            await speak(link.word, language: "zh")
                            if Task.isCancelled { break }
                            if repetition < repeatCount - 1 {
                                try? await Task.sleep(for: .milliseconds(400))
                            }
                        }
                    }

                    if playBefore && !translations.isEmpty {
                        await speakTranslations()
                        if Task.isCancelled { break }
                        try? await Task.sleep(for: .seconds(1.5))
                        if Task.isCancelled { break }
                    }

                    if usePimsleur {
                        await speak(link.word, language: "zh")
                        if Task.isCancelled { break }
                        try? await Task.sleep(for: .milliseconds(500))
                        if Task.isCancelled { break }

                        let chunks = AppleChineseTokenizer.shared.tokenize(link.word).filter { chunk in
                            chunk.unicodeScalars.contains {
                                CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)
                            }
                        }
                        if chunks.count > 1 {
                            var accumulated = ""
                            for chunk in chunks.reversed() {
                                if Task.isCancelled { break }
                                accumulated = chunk + accumulated
                                await speak(accumulated, language: "zh")
                                if Task.isCancelled { break }
                                try? await Task.sleep(for: .milliseconds(400))
                            }
                        }
                        if Task.isCancelled { break }
                        await speakChineseRepeated()
                    } else {
                        await speakChineseRepeated()
                    }
                    if Task.isCancelled { break }

                    if playAfter && !translations.isEmpty {
                        try? await Task.sleep(for: .seconds(1.5))
                        if Task.isCancelled { break }
                        await speakTranslations()
                    }
                    if Task.isCancelled { break }

                    let gap = min(max(1.2 + Double(link.word.count) * 0.25, 1.8), 6.0)
                    try? await Task.sleep(for: .milliseconds(Int(gap * 1000)))
                    if Task.isCancelled { break }
                    index += 1
                }
                if !Task.isCancelled {
                    index = 0
                }
            }
        }
    }

    private func speakTrainText(_ text: String, language: String, voiceIdentifier: String?, rate: Double) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            if Task.isCancelled {
                continuation.resume()
                return
            }
            SpeechSynthesisService.shared.speak(
                text: text,
                language: language,
                rate: rate,
                voiceIdentifier: voiceIdentifier,
                onComplete: { continuation.resume() }
            )
        }
    }

    private func trainVoiceIdentifier(for language: String, randomizeChinese: Bool) -> String? {
        if randomizeChinese, language.lowercased().hasPrefix("zh") {
            let pool = AVSpeechSynthesisVoice.speechVoices().filter {
                $0.language.lowercased().hasPrefix("zh")
                    && !$0.identifier.contains("com.apple.eloquence")
            }
            let candidates = pool.filter { $0.identifier != lastRandomChineseVoiceID }
            if let pick = (candidates.isEmpty ? pool : candidates).randomElement() {
                lastRandomChineseVoiceID = pick.identifier
                return pick.identifier
            }
        }
        return model.voiceIdentifier(for: language)
    }

    private func resolveTrainPlaybackTranslations(for link: ChineseTrainLink) async -> [(text: String, language: String)] {
        var result: [(text: String, language: String)] = []
        var seenLanguages = Set<String>()
        let store = PhraseStore.shared

        for code in store.playbackTranslationLanguages {
            let language = code == "areaB" ? model.targetLanguage : code
            let short = String(language.prefix(2)).lowercased()
            guard short != "zh", seenLanguages.insert(short).inserted else { continue }

            if short == "en", link.source != .vault, !link.gloss.isEmpty {
                result.append((link.gloss, "en"))
                continue
            }
            if let stored = storedTranslation(for: link, language: short) {
                result.append((stored, short))
                continue
            }
            if let cached = translatedGloss(for: link.word, language: short) {
                result.append((cached, short))
                continue
            }
            if let cached = store.explorerPlaybackTranslation(
                for: link.word,
                sourceLanguage: "zh",
                targetLanguage: short
            ) {
                setTranslation(cached, for: link.word, language: short)
                result.append((cached, short))
                continue
            }
            if let translated = try? await TranslatorService.shared.translate(
                text: link.word,
                from: "zh",
                to: short
            ) {
                let trimmed = translated.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                store.saveExplorerPlaybackTranslation(
                    trimmed,
                    for: link.word,
                    sourceLanguage: "zh",
                    targetLanguage: short
                )
                setTranslation(trimmed, for: link.word, language: short)
                result.append((trimmed, short))
            }
        }

        return result
    }

    private func saveTrainAsPlaylist() {
        guard !links.isEmpty else { return }
        let store = PhraseStore.shared
        var phraseIDs: [UUID] = []
        var seen = Set<UUID>()

        for link in links {
            let phraseID: UUID?
            if link.source == .vault, let existingID = link.phraseID {
                phraseID = existingID
            } else {
                let translation = translatedGloss(for: link.word, language: model.targetLanguage) ?? link.gloss
                store.saveOrUpdatePhrase(
                    hanzi: link.word,
                    pinyin: link.pinyin,
                    translation: translation,
                    targetLanguage: model.targetLanguage,
                    sourceLanguage: "zh"
                )
                let normalized = link.word
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .precomposedStringWithCanonicalMapping
                phraseID = store.phrases.first {
                    $0.hanzi.trimmingCharacters(in: .whitespacesAndNewlines)
                        .precomposedStringWithCanonicalMapping == normalized
                        && $0.targetLanguage == model.targetLanguage
                        && $0.playbackSourceLanguage == "zh"
                }?.id
            }

            if let phraseID, seen.insert(phraseID).inserted {
                phraseIDs.append(phraseID)
            }
        }

        guard !phraseIDs.isEmpty else { return }

        if let existing = store.playlists.first(where: { $0.dateFilter == nil && $0.orderedPhraseIDs == phraseIDs }) {
            store.activePlaylistID = existing.id
            savedPlaylistFeedback = "Playlist already saved"
        } else {
            let playlist = store.createPlaylist(name: trainPlaylistName())
            for phraseID in phraseIDs {
                store.ensurePhrase(phraseID, in: playlist.id)
            }
            savedPlaylistFeedback = "Saved · \(phraseIDs.count)"
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            savedPlaylistFeedback = nil
        }
    }

    private func trainPlaylistName() -> String {
        let themeLabel = trainTheme.flatMap { TrainThemes.titles[$0] } ?? source.title
        let seed = links.first.map { String($0.word.prefix(8)) } ?? ""
        return seed.isEmpty ? "Train · \(themeLabel)" : "Train · \(themeLabel) · \(seed)"
    }

    private func loadTranslations() async {
        let languages = translationLanguages

        if !links.isEmpty {
            for link in links {
                for language in languages {
                    guard !Task.isCancelled else { return }
                    if translatedGloss(for: link.word, language: language) != nil { continue }

                    // Vault phrases already carry their saved translation. Use it
                    // instead of translating the sentence again.
                    if let stored = storedTranslation(for: link, language: language) {
                        setTranslation(stored, for: link.word, language: language)
                        continue
                    }

                    if let cached = PhraseStore.shared.explorerPlaybackTranslation(
                        for: link.word,
                        sourceLanguage: "zh",
                        targetLanguage: language
                    ) {
                        setTranslation(cached, for: link.word, language: language)
                        continue
                    }

                    guard let translated = try? await TranslatorService.shared.translate(
                        text: link.word,
                        from: "zh",
                        to: language
                    ) else { continue }
                    guard !Task.isCancelled else { return }

                    PhraseStore.shared.saveExplorerPlaybackTranslation(
                        translated,
                        for: link.word,
                        sourceLanguage: "zh",
                        targetLanguage: language
                    )
                    setTranslation(translated, for: link.word, language: language)
                }
            }
        }

        guard !Task.isCancelled else { return }
        await rebuildHighlights()
    }

    private func rebuildHighlights() async {
        guard !links.isEmpty else {
            highlights = [:]
            return
        }

        let built = await ChineseTrainHighlighter.build(
            links: links,
            translationLanguages: translationLanguages,
            translations: translations
        )
        guard !Task.isCancelled else { return }
        highlights = built
    }

    private func translatedGloss(for word: String, language: String) -> String? {
        translations[word]?[language]
    }

    private func storedTranslation(for link: ChineseTrainLink, language: String) -> String? {
        guard link.source == .vault else { return nil }
        let code = String(language.prefix(2)).lowercased()

        if let generated = link.generatedTranslations.first(where: {
            String($0.key.prefix(2)).lowercased() == code
        })?.value {
            let trimmed = generated.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }

        if let storedLanguage = link.translationLanguage,
           String(storedLanguage.prefix(2)).lowercased() == code {
            let trimmed = link.gloss.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }

        return nil
    }

    private func setTranslation(_ value: String, for word: String, language: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var entry = translations[word] ?? [:]
        entry[language] = trimmed
        translations[word] = entry
    }

    private func speak(_ link: ChineseTrainLink) {
        SpeechSynthesisService.shared.speak(
            text: link.word,
            language: "zh",
            rate: model.speechRate,
            voiceIdentifier: model.voiceIdentifier(for: "zh")
        )
    }

    private func openGoogle(_ link: ChineseTrainLink) {
        let prompt: String
        if link.source == .vault || link.source == .sentences {
            prompt = HTGoogleAI.explainChineseExpression(
                link.word,
                targetLanguageCode: model.targetLanguage
            )
        } else {
            prompt = HTGoogleAI.explainChineseWord(
                link.word,
                pinyin: link.pinyin,
                context: link.word == links.first?.word ? nil : seedText,
                targetLanguageCode: model.targetLanguage
            )
        }
        HTGoogleAI.open(prompt: prompt)
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func save(_ link: ChineseTrainLink) {
        let translation = translatedGloss(for: link.word, language: model.targetLanguage) ?? link.gloss
        PhraseStore.shared.saveOrUpdatePhrase(
            hanzi: link.word,
            pinyin: link.pinyin,
            translation: translation,
            targetLanguage: model.targetLanguage,
            sourceLanguage: "zh"
        )
    }
}

// MARK: - Explorer

private struct TrainExplorerTarget: Identifiable {
    let id = UUID()
    let anchor: String
    let pinyin: String?
}

private struct TrainExplorerContent: View {
    let target: TrainExplorerTarget
    @ObservedObject var model: HTModel
    let onClose: () -> Void

    @State private var groups: [ChineseDriftGroup] = []
    @State private var isLoading = true
    @State private var size: CGSize = HanziExplorerWindowState.loadSize()
    @State private var playbackSession: ExplorerPlaybackSession = ExplorerPlaybackSession(
        initialSize: HanziExplorerWindowState.loadSize()
    ) { ownerID in
        SpeechSynthesisService.shared.stopCurrentPlayback(ifOwnedBy: ownerID)
    }

    var body: some View {
        ChineseDriftPopover(
            anchor: target.anchor,
            pinyin: target.pinyin,
            areaBLanguage: model.targetLanguage,
            sourceContext: model.areaA,
            selectedAnalysisLanguages: model.selectedAnalysisLanguages,
            groups: groups,
            isLoading: isLoading,
            playbackSession: playbackSession,
            onSpeak: { text, language, voiceIdentifier, rate, playbackOwnerID, onComplete in
                SpeechSynthesisService.shared.speak(
                    text: text,
                    language: language,
                    rate: rate,
                    voiceIdentifier: voiceIdentifier,
                    playbackOwnerID: playbackOwnerID,
                    onComplete: onComplete
                )
            },
            voiceIdentifierForLanguage: { language in
                model.voiceIdentifier(for: language)
            },
            onChoose: { text in
                model.replaceAreaA(text)
                onClose()
            },
            onResize: { newSize in
                let clamped = HanziExplorerWindowState.clampedSize(newSize)
                size = clamped
                playbackSession.resizePopover(to: clamped)
                HanziExplorerWindowState.save(size: clamped)
            }
        )
        .frame(width: size.width, height: size.height)
        .background(
            ExplorerWindowFrameReporter { windowFrame in
                HanziExplorerWindowState.save(
                    size: playbackSession.popoverSize,
                    frame: windowFrame
                )
            }
        )
        .task {
            groups = await ChineseDriftService.shared.groups(for: target.anchor, pinyin: target.pinyin)
            isLoading = false
        }
        .onDisappear {
            HanziExplorerWindowState.save(size: playbackSession.popoverSize)
            playbackSession.stop()
        }
    }
}
