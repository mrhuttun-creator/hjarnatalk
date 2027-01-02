import Foundation
import SwiftUI
import AVFoundation
import Combine

final class PhraseStore: ObservableObject {
    static let shared = PhraseStore()
    
    @Published var videoTitleCache: [URL: String] = [:]
    @Published var phrases: [SavedPhrase] = []
    @Published var playlists: [Playlist] = []
    /// Selected playlist for PV playback/management. Kept in sync with `activeTargetPlaylistID`.
    @Published var activePlaylistID: UUID? = nil {
        didSet { if activeTargetPlaylistID != activePlaylistID { activeTargetPlaylistID = activePlaylistID } }
    }
    /// Target playlist for new "Record to Playlist" saves (nil = All Phrases / no playlist append).
    @Published var activeTargetPlaylistID: UUID? = nil {
        didSet {
            if activePlaylistID != activeTargetPlaylistID { activePlaylistID = activeTargetPlaylistID }
            // Empty string means "All Phrases" explicitly; absence means no saved target.
            UserDefaults.standard.set(activeTargetPlaylistID?.uuidString ?? "", forKey: Self.activeTargetPlaylistIDKey)
        }
    }
    @Published var currentlyPlayingPhraseID: UUID? = nil
    /// Row whose source text is currently being spoken, for word-level playback highlight.
    @Published var currentlySpeakingPhraseID: UUID? = nil
    /// UTF-16 range inside `currentlySpeakingPhraseID`'s source text, in the service's coordinates.
    @Published var speechHighlightRange: NSRange? = nil
    @Published var isPlaylistPlaybackPlaying = false
    @Published var pimsleurModeEnabled = false
    @Published var phraseRepeatCount = 3
    @Published var translationBeforeEnabled = false
    @Published var translationAfterEnabled = false
    @Published var voiceMode = "Selected"
    @Published var playbackTranslationLanguages = ["areaB"]
    @Published var rowTranslationLanguage = "areaB"
    /// Multiplier for Phrase Vault wheel/trackpad scrolling (1× = native).
    @Published var scrollSpeed: Double = 1.0
    @Published var currentPlaybackTranslations: [PlaybackTranslation] = []
    @Published var isCurrentPlaybackTranslationsLoading = false
    @Published var pimsleurSuffixStartOffset: Int? = nil
    @Published var chineseVoiceIdentifier: String? {
        didSet {
            if let chineseVoiceIdentifier {
                UserDefaults.standard.set(chineseVoiceIdentifier, forKey: Self.chineseVoiceDefaultsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.chineseVoiceDefaultsKey)
            }
        }
    }
    @Published var speechRate: Double {
        didSet {
            UserDefaults.standard.set(speechRate, forKey: Self.speechRateDefaultsKey)
        }
    }
    
    private let pvSettingsKey = "PV.previousSettings"
    private let explorerPlaybackTranslationsKey = "Explorer.playbackTranslations"
    private var explorerPlaybackTranslations: [String: String] = [:]

    func savePVSettings(_ settings: PVSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: pvSettingsKey)
    }

    func loadPVSettings() -> PVSettings? {
        guard let data = UserDefaults.standard.data(forKey: pvSettingsKey) else {
            return nil
        }
        return try? JSONDecoder().decode(PVSettings.self, from: data)
    }

    func explorerPlaybackTranslation(
        for sourceText: String,
        sourceLanguage: String = "zh",
        targetLanguage: String
    ) -> String? {
        explorerPlaybackTranslations[explorerTranslationCacheKey(
            sourceText: sourceText,
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage
        )]
    }

    func saveExplorerPlaybackTranslation(
        _ translation: String,
        for sourceText: String,
        sourceLanguage: String = "zh",
        targetLanguage: String
    ) {
        guard !translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        explorerPlaybackTranslations[explorerTranslationCacheKey(
            sourceText: sourceText,
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage
        )] = translation
        UserDefaults.standard.set(explorerPlaybackTranslations, forKey: explorerPlaybackTranslationsKey)
    }

    private func explorerTranslationCacheKey(
        sourceText: String,
        sourceLanguage: String,
        targetLanguage: String
    ) -> String {
        "\(sourceLanguage.lowercased())|\(targetLanguage.lowercased())|\(sourceText)"
    }

    private static let speechRateDefaultsKey = "speechRate"
    private static let chineseVoiceDefaultsKey = "chineseVoiceIdentifier"
    private static let activeTargetPlaylistIDKey = "HT.activeTargetPlaylistID"

    private var phrasesFileURL: URL {
        let paths = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        let appSupportDir = paths[0].appendingPathComponent("HjarnaTalk", isDirectory: true)
        try? FileManager.default.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
        return appSupportDir.appendingPathComponent("phrases.json")
    }

    private var playlistsFileURL: URL {
        let paths = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        let appSupportDir = paths[0].appendingPathComponent("HjarnaTalk", isDirectory: true)
        try? FileManager.default.createDirectory(at: appSupportDir, withIntermediateDirectories: true)
        return appSupportDir.appendingPathComponent("playlists.json")
    }

    init() {
        speechRate = UserDefaults.standard.object(forKey: Self.speechRateDefaultsKey) as? Double ?? 0.30
        chineseVoiceIdentifier = UserDefaults.standard.string(forKey: Self.chineseVoiceDefaultsKey)
        explorerPlaybackTranslations = UserDefaults.standard.dictionary(forKey: explorerPlaybackTranslationsKey) as? [String: String] ?? [:]
        load()
        _ = restorePersistedTargetPlaylist()

        if let settings = loadPVSettings() {
            phraseRepeatCount = settings.repeatCount
            translationBeforeEnabled = settings.translationBeforeEnabled
            translationAfterEnabled = settings.translationAfterEnabled
            voiceMode = settings.voiceMode
            playbackTranslationLanguages = settings.translationLanguages
            rowTranslationLanguage = settings.rowTranslationLanguage
            scrollSpeed = min(max(settings.scrollSpeed, 1.0), 5.0)
        }
    }

    /// Restores the persisted target playlist, falling back to All Phrases if
    /// that playlist was deleted. Returns whether a saved target was present.
    @discardableResult
    func restorePersistedTargetPlaylist() -> Bool {
        guard let saved = UserDefaults.standard.string(forKey: Self.activeTargetPlaylistIDKey) else {
            return false
        }
        if saved.isEmpty {
            activeTargetPlaylistID = nil
            return true
        }
        if let id = UUID(uuidString: saved), playlists.contains(where: { $0.id == id }) {
            activeTargetPlaylistID = id
            return true
        }
        UserDefaults.standard.removeObject(forKey: Self.activeTargetPlaylistIDKey)
        activeTargetPlaylistID = nil
        return true
    }

    func fetchYouTubeTitle(for url: URL) {
        guard videoTitleCache[url] == nil else { return }
        Task {
            let oembedURLString = "https://www.youtube.com/oembed?url=\(url.absoluteString)&format=json"
            guard let endpoint = URL(string: oembedURLString) else { return }
            do {
                let (data, _) = try await URLSession.shared.data(from: endpoint)
                if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let title = json["title"] as? String {
                    await MainActor.run {
                        self.videoTitleCache[url] = title
                    }
                }
            } catch {
                await MainActor.run {
                    self.videoTitleCache[url] = url.absoluteString
                }
            }
        }
    }

    var activePlaylist: Playlist? {
        get {
            if let currentID = activePlaylistID, let found = playlists.first(where: { $0.id == currentID }) {
                return found
            }
            return playlists.first
        }
        set {
            if let newValue = newValue, let index = playlists.firstIndex(where: { $0.id == newValue.id }) {
                playlists[index] = newValue
                activePlaylistID = newValue.id
                persistPlaylists()
            }
        }
    }
    
    func createPlaylist(name: String) -> Playlist {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? "New Playlist" : trimmed
        let newPlaylist = Playlist(name: finalName, orderedPhraseIDs: [])
        var updatedPlaylists = playlists
        updatedPlaylists.append(newPlaylist)
        playlists = updatedPlaylists
        activePlaylistID = newPlaylist.id
        persistPlaylists()
        return newPlaylist
    }

    /// Appends a saved phrase to a playlist (no-op for All Phrases / missing / filtered / duplicate).
    func appendPhrase(_ phraseID: UUID, to playlistID: UUID?) {
        guard let playlistID,
              let index = playlists.firstIndex(where: { $0.id == playlistID }),
              playlists[index].dateFilter == nil else { return }
        guard !playlists[index].orderedPhraseIDs.contains(phraseID) else { return }
        var updatedPlaylists = playlists
        updatedPlaylists[index].orderedPhraseIDs.append(phraseID)
        playlists = updatedPlaylists
        persistPlaylists()
    }

    @discardableResult
    func activateRecapPlaylist(command: String, calendar: Calendar = .current) throws -> Playlist {
        let request = try RecapPlaylistRequest.parse(command, calendar: calendar)
        var updatedPlaylists = playlists
        let playlistID: UUID
        let activePlaylist: Playlist

        if let index = updatedPlaylists.firstIndex(where: { $0.dateFilter?.commandKey == request.filter.commandKey }) {
            updatedPlaylists[index].name = request.name
            updatedPlaylists[index].dateFilter = request.filter
            playlistID = updatedPlaylists[index].id
            activePlaylist = updatedPlaylists[index]
        } else {
            let playlist = Playlist(name: request.name, dateFilter: request.filter)
            updatedPlaylists.append(playlist)
            playlistID = playlist.id
            activePlaylist = playlist
        }

        playlists = updatedPlaylists
        activePlaylistID = playlistID
        persistPlaylists()
        return activePlaylist
    }

    @discardableResult
    func duplicatePlaylist(id: UUID, name: String) -> Playlist? {
        guard let source = playlists.first(where: { $0.id == id }) else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let phraseIDs = source.dateFilter == nil
            ? source.orderedPhraseIDs
            : resolvedPhrasesForPlaylist(id).map(\.id)
        let copy = Playlist(
            name: trimmed.isEmpty ? "\(source.name) Copy" : trimmed,
            orderedPhraseIDs: phraseIDs,
            phraseBreakdowns: source.phraseBreakdowns
        )
        playlists.append(copy)
        activePlaylistID = copy.id
        persistPlaylists()
        return copy
    }

    func renamePlaylist(id: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = playlists.firstIndex(where: { $0.id == id }) else { return }
        var updatedPlaylists = playlists
        updatedPlaylists[index].name = trimmed
        playlists = updatedPlaylists
        persistPlaylists()
    }

    func deletePlaylist(id: UUID) {
        var updatedPlaylists = playlists
        updatedPlaylists.removeAll { $0.id == id }
        playlists = updatedPlaylists
        if activePlaylistID == id {
            activePlaylistID = playlists.first?.id
        }
        persistPlaylists()
    }

    func movePlaylist(id: UUID, offset: Int) {
        guard offset == -1 || offset == 1,
              let currentIndex = playlists.firstIndex(where: { $0.id == id }) else { return }
        let destinationIndex = currentIndex + offset
        guard playlists.indices.contains(destinationIndex) else { return }

        var updatedPlaylists = playlists
        updatedPlaylists.swapAt(currentIndex, destinationIndex)
        playlists = updatedPlaylists
        persistPlaylists()
    }

    func isPhraseSelectedInActivePlaylist(_ phraseID: UUID) -> (isSelected: Bool, index: Int?) {
        guard let playlist = activePlaylist else { return (false, nil) }
        if let filter = playlist.dateFilter,
           let phrase = phrases.first(where: { $0.id == phraseID }) {
            return (filter.includes(phrase.dateAdded, now: Date(), calendar: .current), nil)
        }
        guard let idx = playlist.orderedPhraseIDs.firstIndex(of: phraseID) else { return (false, nil) }
        return (true, idx + 1)
    }

    func togglePhraseInActivePlaylist(_ phraseID: UUID) {
        let targetPlaylistID: UUID
        if let currentID = activePlaylistID, playlists.contains(where: { $0.id == currentID }) {
            targetPlaylistID = currentID
        } else if let first = playlists.first {
            targetPlaylistID = first.id
            activePlaylistID = first.id
        } else {
            let newDefault = createPlaylist(name: "My Playlist")
            targetPlaylistID = newDefault.id
            activePlaylistID = targetPlaylistID
        }

        guard let index = playlists.firstIndex(where: { $0.id == targetPlaylistID }),
              playlists[index].dateFilter == nil else { return }

        var updatedPlaylists = playlists
        var currentIDs = updatedPlaylists[index].orderedPhraseIDs
        if let existingIdx = currentIDs.firstIndex(of: phraseID) {
            currentIDs.remove(at: existingIdx)
        } else {
            currentIDs.append(phraseID)
        }
        updatedPlaylists[index].orderedPhraseIDs = currentIDs
        playlists = updatedPlaylists
        persistPlaylists()
    }

    func removePhrase(_ phraseID: UUID, from playlistID: UUID) {
        guard let index = playlists.firstIndex(where: { $0.id == playlistID }),
              playlists[index].dateFilter == nil else { return }
        var updatedPlaylists = playlists
        updatedPlaylists[index].orderedPhraseIDs.removeAll { $0 == phraseID }
        updatedPlaylists[index].phraseBreakdowns[phraseID] = nil
        playlists = updatedPlaylists
        persistPlaylists()
    }

    func movePhraseInActivePlaylist(_ phraseID: UUID, offset: Int) {
        guard offset == -1 || offset == 1,
              let playlistID = activePlaylistID,
              let playlistIndex = playlists.firstIndex(where: { $0.id == playlistID }),
              playlists[playlistIndex].dateFilter == nil else { return }

        var updatedPlaylists = playlists
        var phraseIDs = updatedPlaylists[playlistIndex].orderedPhraseIDs
        guard let currentIndex = phraseIDs.firstIndex(of: phraseID) else { return }
        let destinationIndex = currentIndex + offset
        guard phraseIDs.indices.contains(destinationIndex) else { return }

        phraseIDs.swapAt(currentIndex, destinationIndex)
        updatedPlaylists[playlistIndex].orderedPhraseIDs = phraseIDs
        playlists = updatedPlaylists
        persistPlaylists()
    }

    func movePhraseInMainList(_ phraseID: UUID, offset: Int) {
        guard offset == -1 || offset == 1,
              let currentIndex = phrases.firstIndex(where: { $0.id == phraseID }) else { return }
        let destinationIndex = currentIndex + offset
        guard phrases.indices.contains(destinationIndex) else { return }

        var updatedPhrases = phrases
        updatedPhrases.swapAt(currentIndex, destinationIndex)
        phrases = updatedPhrases
        persistPhrases()
    }

    func resolvedPhrasesForPlaylist(_ playlistID: UUID) -> [SavedPhrase] {
        guard let playlist = playlists.first(where: { $0.id == playlistID }) else { return [] }
        if let dateFilter = playlist.dateFilter {
            let now = Date()
            return phrases.enumerated()
                .filter { dateFilter.includes($0.element.dateAdded, now: now, calendar: .current) }
                .sorted { lhs, rhs in
                    if lhs.element.dateAdded == rhs.element.dateAdded {
                        return lhs.offset < rhs.offset
                    }
                    return lhs.element.dateAdded < rhs.element.dateAdded
                }
                .map { $0.element }
        }
        return playlist.orderedPhraseIDs.compactMap { id in
            phrases.first(where: { $0.id == id })
        }
    }

    func phraseBreakdown(for phraseID: UUID, in playlistID: UUID) -> PhraseBreakdown? {
        playlists.first(where: { $0.id == playlistID })?.phraseBreakdowns[phraseID]
    }

    func ensurePhrase(_ phraseID: UUID, in playlistID: UUID) {
        guard let playlistIndex = playlists.firstIndex(where: { $0.id == playlistID }),
              playlists[playlistIndex].dateFilter == nil,
              !playlists[playlistIndex].orderedPhraseIDs.contains(phraseID) else { return }
        var updatedPlaylists = playlists
        updatedPlaylists[playlistIndex].orderedPhraseIDs.append(phraseID)
        playlists = updatedPlaylists
        persistPlaylists()
    }

    func setPhraseBreakdown(_ breakdown: PhraseBreakdown, for phraseID: UUID, in playlistID: UUID) {
        guard let playlistIndex = playlists.firstIndex(where: { $0.id == playlistID }) else { return }
        var updatedPlaylists = playlists
        updatedPlaylists[playlistIndex].phraseBreakdowns[phraseID] = breakdown
        playlists = updatedPlaylists
        persistPlaylists()
    }

    func copyPhraseBreakdown(for phraseID: UUID, from sourcePlaylistID: UUID, to destinationPlaylistID: UUID) {
        guard let breakdown = phraseBreakdown(for: phraseID, in: sourcePlaylistID),
              let destinationIndex = playlists.firstIndex(where: { $0.id == destinationPlaylistID }) else { return }
        var updatedPlaylists = playlists
        if updatedPlaylists[destinationIndex].dateFilter == nil,
           !updatedPlaylists[destinationIndex].orderedPhraseIDs.contains(phraseID) {
            updatedPlaylists[destinationIndex].orderedPhraseIDs.append(phraseID)
        }
        updatedPlaylists[destinationIndex].phraseBreakdowns[phraseID] = breakdown
        playlists = updatedPlaylists
        persistPlaylists()
    }

    func savePhrase(
        hanzi: String,
        pinyin: String,
        translation: String,
        targetLanguage: String,
        sourceLanguage: String = "zh",
        notes: String? = nil,
        sourceURL: String? = nil,
        sourceTimestamp: Double? = nil
    ) {
        guard !hanzi.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let newPhrase = SavedPhrase(
            hanzi: hanzi,
            pinyin: pinyin,
            translation: translation,
            targetLanguage: targetLanguage,
            sourceLanguage: sourceLanguage,
            notes: notes,
            sourceURL: sourceURL,
            sourceTimestamp: sourceTimestamp
        )
        var updatedPhrases = phrases
        updatedPhrases.insert(newPhrase, at: 0)
        phrases = updatedPhrases
        persistPhrases()
    }

    /// Returns the saved/updated phrase id (nil if input was empty).
    @discardableResult
    func saveOrUpdatePhrase(
        hanzi: String,
        pinyin: String,
        /// Omit to save Area A only. Existing `translation` values are kept;
        /// nil never clears a translation saved earlier (or added later with
        /// the Phrase Vault pencil).
        translation: String? = nil,
        targetLanguage: String,
        sourceLanguage: String = "zh",
        notes: String? = nil,
        sourceURL: String? = nil,
        sourceTimestamp: Double? = nil
    ) -> UUID? {
        let normalizedHanzi = hanzi.trimmingCharacters(in: .whitespacesAndNewlines)
            .precomposedStringWithCanonicalMapping
        guard !normalizedHanzi.isEmpty else { return nil }

        if let existing = phrases.first(where: {
            $0.hanzi.trimmingCharacters(in: .whitespacesAndNewlines)
                .precomposedStringWithCanonicalMapping == normalizedHanzi
                && $0.targetLanguage == targetLanguage
                && $0.playbackSourceLanguage == String(sourceLanguage.lowercased().prefix(2))
        }) {
            updatePhrase(
                id: existing.id,
                hanzi: hanzi,
                pinyin: pinyin,
                translation: translation,
                notes: notes,
                sourceLanguage: sourceLanguage,
                sourceURL: sourceURL,
                sourceTimestamp: sourceTimestamp
            )
            return existing.id
        } else {
            let newPhrase = SavedPhrase(
                hanzi: hanzi,
                pinyin: pinyin,
                translation: translation ?? "",
                targetLanguage: targetLanguage,
                sourceLanguage: sourceLanguage,
                notes: notes,
                sourceURL: sourceURL,
                sourceTimestamp: sourceTimestamp
            )
            var updatedPhrases = phrases
            updatedPhrases.insert(newPhrase, at: 0)
            phrases = updatedPhrases
            persistPhrases()
            return newPhrase.id
        }
    }

    func updatePhrase(
        id: UUID,
        hanzi: String,
        pinyin: String,
        translation: String?,
        notes: String?,
        sourceLanguage: String? = nil,
        sourceURL: String? = nil,
        sourceTimestamp: Double? = nil
    ) {
        guard !hanzi.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let index = phrases.firstIndex(where: { $0.id == id }) else { return }
        var updatedPhrases = phrases
        let previousHanzi = updatedPhrases[index].hanzi
        let previousSourceLanguage = updatedPhrases[index].playbackSourceLanguage
        updatedPhrases[index].hanzi = hanzi
        updatedPhrases[index].pinyin = pinyin
        if let sourceLanguage {
            updatedPhrases[index].sourceLanguage = sourceLanguage
        }
        if let translation {
            updatedPhrases[index].translation = translation
        }
        if updatedPhrases[index].hanzi != previousHanzi
            || updatedPhrases[index].playbackSourceLanguage != previousSourceLanguage {
            updatedPhrases[index].generatedTranslations.removeAll()
            updatedPhrases[index].generatedTranslationSources.removeAll()
            // A judgement belongs to the exact Chinese text. If that changes,
            // the badge must be earned again rather than silently carried over.
            updatedPhrases[index].naturalnessBadge = nil
            updatedPhrases[index].naturalnessNote = nil
            updatedPhrases[index].naturalnessEvaluatedAt = nil
            updatedPhrases[index].naturalnessQuery = nil
            updatedPhrases[index].naturalnessAnswer = nil
            updatedPhrases[index].naturalnessAlternatives = []
            updatedPhrases[index].naturalnessSearchMode = nil
        }
        updatedPhrases[index].notes = notes
        if let sourceURL { updatedPhrases[index].sourceURL = sourceURL }
        if let sourceTimestamp { updatedPhrases[index].sourceTimestamp = sourceTimestamp }
        phrases = updatedPhrases
        persistPhrases()
    }

    /// Records (or clears) a naturalness judgement without touching the phrase text.
    /// The question, raw answer and similar phrases are kept for later review.
    func setNaturalness(
        for id: UUID,
        badge: ChineseNaturalness?,
        note: String?,
        query: String? = nil,
        answer: String? = nil,
        alternatives: [String] = [],
        searchMode: String? = nil
    ) {
        guard let index = phrases.firstIndex(where: { $0.id == id }) else { return }
        var updatedPhrases = phrases
        let isClearing = badge == nil
        updatedPhrases[index].naturalnessBadge = badge?.rawValue
        updatedPhrases[index].naturalnessNote = isClearing ? nil : note
        updatedPhrases[index].naturalnessEvaluatedAt = isClearing ? nil : Date()
        updatedPhrases[index].naturalnessQuery = isClearing ? nil : query
        updatedPhrases[index].naturalnessAnswer = isClearing ? nil : answer
        updatedPhrases[index].naturalnessAlternatives = isClearing ? [] : alternatives
        updatedPhrases[index].naturalnessSearchMode = isClearing ? nil : searchMode
        phrases = updatedPhrases
        persistPhrases()
    }

    func updateNotes(for id: UUID, notes: String?) {
        if let index = phrases.firstIndex(where: { $0.id == id }) {
            var updatedPhrases = phrases
            updatedPhrases[index].notes = notes
            phrases = updatedPhrases
            persistPhrases()
        }
    }

    func updateTranslation(for id: UUID, translation: String) {
        guard let index = phrases.firstIndex(where: { $0.id == id }) else { return }
        var updatedPhrases = phrases
        updatedPhrases[index].translation = translation
        phrases = updatedPhrases
        persistPhrases()
    }

    func generatedTranslation(
        for id: UUID,
        languageCode: String,
        sourceText: String,
        sourceLanguage: String
    ) -> String? {
        guard let phrase = phrases.first(where: { $0.id == id }),
              let translation = phrase.generatedTranslations[languageCode.lowercased()],
              let source = phrase.generatedTranslationSources[languageCode.lowercased()],
              Self.normalized(source.sourceText) == Self.normalized(sourceText),
              String(source.sourceLanguage.lowercased().prefix(2)) == String(sourceLanguage.lowercased().prefix(2)) else {
            return nil
        }
        return translation
    }

    func saveGeneratedTranslation(
        _ translation: String,
        for id: UUID,
        languageCode: String,
        sourceText: String,
        sourceLanguage: String
    ) {
        guard !translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let index = phrases.firstIndex(where: { $0.id == id }),
              phrases[index].hanzi == sourceText,
              phrases[index].playbackSourceLanguage == sourceLanguage.lowercased() else { return }

        let key = languageCode.lowercased()
        var updatedPhrases = phrases
        updatedPhrases[index].generatedTranslations[key] = translation
        updatedPhrases[index].generatedTranslationSources[key] = GeneratedTranslationSource(
            sourceText: sourceText,
            sourceLanguage: String(sourceLanguage.lowercased().prefix(2))
        )
        phrases = updatedPhrases
        persistPhrases()
    }

    private static func normalized(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }

    // MARK: - Duplicate merging and playback-language persistence

    /// Number of phrase records removable by merging same-Hanzi duplicates
    /// that differ only by saved target language.
    var duplicatePhraseRemovableCount: Int {
        duplicatePhraseGroups().values.reduce(0) { $0 + max(0, $1.count - 1) }
    }

    private func duplicatePhraseGroups() -> [String: [SavedPhrase]] {
        Dictionary(grouping: phrases) {
            "\(Self.normalized($0.hanzi))|\($0.playbackSourceLanguage)"
        }.filter { $0.value.count > 1 }
    }

    private static func naturalnessRank(_ badge: String?) -> Int {
        switch badge?.lowercased() {
        case "natural chinese": return 0
        case "plausible chinese": return 1
        case "crap, maybe meaningful": return 2
        case "complete gibberish": return 3
        default: return 4
        }
    }

    /// Persists the playback translation-language selection into both the
    /// live store value (read by Train playback) and the saved PV settings
    /// (read by Phrase Vault on appear), so the two cannot drift apart.
    func setPlaybackTranslationLanguages(_ codes: [String]) {
        playbackTranslationLanguages = codes
        var settings = loadPVSettings() ?? PVSettings()
        settings.translationLanguages = codes
        savePVSettings(settings)
    }

    /// Global default for the translation language shown on Phrase Vault rows.
    func setRowTranslationLanguage(_ code: String) {
        rowTranslationLanguage = code
        var settings = loadPVSettings() ?? PVSettings()
        settings.rowTranslationLanguage = code
        savePVSettings(settings)
    }

    /// Per-row override. `nil` returns the row to the global setting.
    func setDisplayTranslationLanguage(for id: UUID, languageCode: String?) {
        guard let index = phrases.firstIndex(where: { $0.id == id }) else { return }
        var updatedPhrases = phrases
        updatedPhrases[index].displayTranslationLanguage = languageCode
        phrases = updatedPhrases
        persistPhrases()
    }

    /// Merges duplicate phrases (same Hanzi + source language, saved under
    /// different target languages) into one canonical record per group:
    /// translations union into `generatedTranslations`, notes concatenated,
    /// best naturalness evaluation kept, and playlist memberships +
    /// per-playlist breakdowns remapped to the survivor. Timestamped
    /// backups of both data files are written first; aborts if backup fails.
    @discardableResult
    func mergeDuplicatePhrases() -> Int {
        let groups = duplicatePhraseGroups()
        guard !groups.isEmpty else { return 0 }
        guard backupDataFilesForMerge() else { return 0 }

        var idMap: [UUID: UUID] = [:]
        var mergedByID: [UUID: SavedPhrase] = [:]

        for group in groups.values {
            let sorted = group.sorted { lhs, rhs in
                let leftRank = Self.naturalnessRank(lhs.naturalnessBadge)
                let rightRank = Self.naturalnessRank(rhs.naturalnessBadge)
                if leftRank != rightRank { return leftRank < rightRank }
                if lhs.generatedTranslations.count != rhs.generatedTranslations.count {
                    return lhs.generatedTranslations.count > rhs.generatedTranslations.count
                }
                let leftHasNotes = !(lhs.notes?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                let rightHasNotes = !(rhs.notes?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                if leftHasNotes != rightHasNotes { return leftHasNotes }
                return lhs.dateAdded > rhs.dateAdded
            }
            guard let canonicalFirst = sorted.first else { continue }
            var canonical = canonicalFirst

            for duplicate in sorted.dropFirst() {
                idMap[duplicate.id] = canonical.id

                for (language, text) in duplicate.generatedTranslations
                where canonical.generatedTranslations[language] == nil {
                    canonical.generatedTranslations[language] = text
                    if let source = duplicate.generatedTranslationSources[language] {
                        canonical.generatedTranslationSources[language] = source
                    }
                }
                if duplicate.targetLanguage != canonical.targetLanguage,
                   canonical.generatedTranslations[duplicate.targetLanguage] == nil,
                   !duplicate.translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    canonical.generatedTranslations[duplicate.targetLanguage] = duplicate.translation
                    canonical.generatedTranslationSources[duplicate.targetLanguage] = GeneratedTranslationSource(
                        sourceText: duplicate.hanzi,
                        sourceLanguage: duplicate.playbackSourceLanguage
                    )
                }

                if let duplicateNotes = duplicate.notes?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !duplicateNotes.isEmpty {
                    let existing = canonical.notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    if !existing.contains(duplicateNotes) {
                        canonical.notes = existing.isEmpty ? duplicateNotes : existing + "\n\n" + duplicateNotes
                    }
                }

                if canonical.sourceURL == nil {
                    canonical.sourceURL = duplicate.sourceURL
                    canonical.sourceTimestamp = duplicate.sourceTimestamp
                }
                if canonical.sourcePhraseID == nil {
                    canonical.sourcePhraseID = duplicate.sourcePhraseID
                }
            }

            mergedByID[canonical.id] = canonical
        }

        guard !idMap.isEmpty else { return 0 }

        var newPhrases: [SavedPhrase] = []
        newPhrases.reserveCapacity(phrases.count - idMap.count)
        for phrase in phrases where idMap[phrase.id] == nil {
            newPhrases.append(mergedByID[phrase.id] ?? phrase)
        }
        phrases = newPhrases

        for index in phrases.indices {
            if let sourceID = phrases[index].sourcePhraseID {
                let remapped = idMap[sourceID] ?? sourceID
                phrases[index].sourcePhraseID = remapped == phrases[index].id ? nil : remapped
            }
        }

        for index in playlists.indices {
            var seen = Set<UUID>()
            var remappedIDs: [UUID] = []
            for oldID in playlists[index].orderedPhraseIDs {
                let newID = idMap[oldID] ?? oldID
                if seen.insert(newID).inserted {
                    remappedIDs.append(newID)
                }
            }
            playlists[index].orderedPhraseIDs = remappedIDs

            var remappedBreakdowns: [UUID: PhraseBreakdown] = [:]
            for (phraseID, breakdown) in playlists[index].phraseBreakdowns {
                let newID = idMap[phraseID] ?? phraseID
                if remappedBreakdowns[newID] == nil {
                    remappedBreakdowns[newID] = breakdown
                }
            }
            playlists[index].phraseBreakdowns = remappedBreakdowns
        }

        persistPhrases()
        persistPlaylists()
        return idMap.count
    }

    private func backupDataFilesForMerge() -> Bool {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let backupDir = phrasesFileURL
            .deletingLastPathComponent()
            .appendingPathComponent("backups/\(formatter.string(from: Date()))", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: backupDir, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: phrasesFileURL.path) {
                try FileManager.default.copyItem(
                    at: phrasesFileURL,
                    to: backupDir.appendingPathComponent("phrases.json")
                )
            }
            if FileManager.default.fileExists(atPath: playlistsFileURL.path) {
                try FileManager.default.copyItem(
                    at: playlistsFileURL,
                    to: backupDir.appendingPathComponent("playlists.json")
                )
            }
            return true
        } catch {
            print("❌ Failed to back up vault data before merge: \(error)")
            return false
        }
    }

    func deletePhrase(id: UUID) {
        var updatedPhrases = phrases
        updatedPhrases.removeAll { $0.id == id }
        phrases = updatedPhrases

        var updatedPlaylists = playlists
        for i in updatedPlaylists.indices {
            updatedPlaylists[i].orderedPhraseIDs.removeAll { $0 == id }
            updatedPlaylists[i].phraseBreakdowns[id] = nil
        }
        playlists = updatedPlaylists

        persistPhrases()
        persistPlaylists()
    }

    func persistPhrases() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .prettyPrinted
            let data = try encoder.encode(phrases)
            try data.write(to: phrasesFileURL, options: [.atomic, .completeFileProtection])
        } catch {
            print("❌ Failed to save phrases: \(error)")
        }
    }

    private func persistPlaylists() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .prettyPrinted
            let data = try encoder.encode(playlists)
            try data.write(to: playlistsFileURL, options: [.atomic, .completeFileProtection])
        } catch {
            print("❌ Failed to save playlists: \(error)")
        }
    }

    private func load() {
        if FileManager.default.fileExists(atPath: phrasesFileURL.path) {
            do {
                let data = try Data(contentsOf: phrasesFileURL)
                phrases = try JSONDecoder().decode([SavedPhrase].self, from: data)
            } catch {
                print("❌ Failed to load phrases: \(error)")
            }
        }

        if FileManager.default.fileExists(atPath: playlistsFileURL.path) {
            do {
                let data = try Data(contentsOf: playlistsFileURL)
                playlists = try JSONDecoder().decode([Playlist].self, from: data)
                activePlaylistID = playlists.first?.id
            } catch {
                print("❌ Failed to load playlists: \(error)")
            }
        }
    }
}

// MARK: - Evaluation / Notes bridge

