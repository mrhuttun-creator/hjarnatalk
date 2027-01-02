import Foundation
import AVFoundation
import ApplicationServices
import Combine
import Speech
import NaturalLanguage
import SwiftUI

struct TranslationPackIssue: Equatable {
    let source: String
    let target: String
    let status: TranslationPackStatus
}

struct PendingAreaARequest: Equatable {
    enum Kind: Equatable {
        case text(String)
        case focusOnly
    }

    let id = UUID()
    let kind: Kind
    let requestedAt = Date()

    var isExpired: Bool {
        Date().timeIntervalSince(requestedAt) > 30
    }
}

/// Shared routing state for text captured outside HT.
///
/// The global hotkey can run before a main window exists, so captured text is
/// held here until a ContentView is ready to consume it. A one-shot
/// NotificationCenter post would be lost in that window-creation gap.
final class WindowLinkState: ObservableObject {
    static let shared = WindowLinkState()
    @Published var activeWindowID: UUID?
    private(set) var pendingAreaARequest: PendingAreaARequest?

    /// Sent after `pendingAreaARequest` has been stored. `@Published` fires
    /// during `willSet`, so its subscribers would read the previous request.
    private let areaARequestSubject = PassthroughSubject<Void, Never>()
    var areaARequestSignal: AnyPublisher<Void, Never> {
        areaARequestSubject.eraseToAnyPublisher()
    }

    private init() {}

    func requestAreaA(_ kind: PendingAreaARequest.Kind) {
        pendingAreaARequest = PendingAreaARequest(kind: kind)
        areaARequestSubject.send(())
    }

    @discardableResult
    func takeAreaAText(for windowID: UUID?) -> String? {
        guard let pending = pendingAreaARequest, !pending.isExpired else {
            if pendingAreaARequest?.isExpired == true { pendingAreaARequest = nil }
            return nil
        }
        if let windowID, let activeWindowID, activeWindowID != windowID {
            return nil
        }
        guard case .text(let text) = pending.kind else { return nil }
        pendingAreaARequest = nil
        return text
    }

    @discardableResult
    func takeAreaAFocus(for windowID: UUID?) -> Bool {
        guard let pending = pendingAreaARequest, !pending.isExpired else {
            if pendingAreaARequest?.isExpired == true { pendingAreaARequest = nil }
            return false
        }
        if let windowID, let activeWindowID, activeWindowID != windowID {
            return false
        }
        guard case .focusOnly = pending.kind else { return false }
        pendingAreaARequest = nil
        return true
    }

    func clearActiveWindow(_ windowID: UUID) {
        if activeWindowID == windowID {
            activeWindowID = nil
        }
    }

    /// Windows currently in chunk step mode. Lets the key monitor swallow Esc
    /// only there, leaving Esc native (popover dismissal) everywhere else.
    private(set) var chunkStepWindowIDs: Set<UUID> = []

    func setChunkStepActive(_ active: Bool, windowID: UUID) {
        if active {
            chunkStepWindowIDs.insert(windowID)
        } else {
            chunkStepWindowIDs.remove(windowID)
        }
    }

    func isChunkStepActive(windowID: UUID) -> Bool {
        chunkStepWindowIDs.contains(windowID)
    }
}

enum SpeechState {
    case idle
    case recording
    case processing
}

@MainActor
final class HTModel: ObservableObject {

    var chineseVoiceIdentifier: String? {
        get { PhraseStore.shared.chineseVoiceIdentifier }
        set { PhraseStore.shared.chineseVoiceIdentifier = newValue }
    }
    @Published var englishVoiceIdentifier: String? = nil
    @Published var russianVoiceIdentifier: String? = nil
    @Published var finnishVoiceIdentifier: String? = nil
    @Published var swedishVoiceIdentifier: String? = nil
    @Published var enableBrokenPhoneSwap: Bool = false
    let windowID = UUID()

    /// Actual AppKit content width of this model's window, kept in sync by
    /// WindowAccessor. Header layouts key their narrow/wide branches off
    /// this instead of GeometryReader proposals, which can transiently
    /// report fitting widths during activation layout passes.
    @Published var windowContentWidth: CGFloat = 520

    func updateWindowContentWidth(_ width: CGFloat) {
        guard width > 0, abs(width - windowContentWidth) > 0.5 else { return }
        windowContentWidth = width
    }

    let launchTimestamp: String = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: Date())
    }()
    
    init() {
        processController.activate()
        refreshPermissions()

        // Keep all open HT Main windows in sync when any window changes a font size.
        fontSettingsObserver = NotificationCenter.default.addObserver(
            forName: FontSettings.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.syncFontSettingsFromDefaults()
            }
        }

        // Show the last known server-side quota immediately on launch
        // instead of waiting for the first AI press of the session.
        openRouterQuotaSummary = OpenRouterTranslationService.shared.quotaSummary

        // A new window's model exists before its ContentView can subscribe to
        // notifications. Consume text captured by the hotkey here so the first
        // press reaches Area A even when the hotkey had to create this window.
        if let capturedText = WindowLinkState.shared.takeAreaAText(for: nil) {
            notes = ""
            loadCapturedPhraseIntoAreaA(capturedText)
        }
    }

    deinit {
        if let fontSettingsObserver {
            NotificationCenter.default.removeObserver(fontSettingsObserver)
        }
    }
    
    let processController = AudioProcessController()

    @Published var selectedProcess: AudioProcess?

    private static let preferredSystemAudioProcessName = "Safari Graphics and Media"

    /// Persisted HT Main font sizes. Each window's model loads these on
    /// creation and saves on change, and other open HT Main windows are
    /// notified so their sliders stay in sync.
    private enum FontSettings {
        static let fontSizeKey = "HT.fontSize"
        static let hanziFontSizeKey = "HT.hanziFontSize"
        static let latinFontSizeKey = "HT.latinFontSize"
        static let areaCFontSizeKey = "HT.areaCFontSize"
        static let didChangeNotification = Notification.Name("HTFontSettingsDidChange")

        static func load(_ key: String, fallback: CGFloat, range: ClosedRange<CGFloat>) -> CGFloat {
            guard UserDefaults.standard.object(forKey: key) != nil else { return fallback }
            let value = CGFloat(UserDefaults.standard.double(forKey: key))
            return min(max(value, range.lowerBound), range.upperBound)
        }

        static func save(_ value: CGFloat, _ key: String) {
            UserDefaults.standard.set(Double(value), forKey: key)
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
        }
    }

    private var fontSettingsObserver: NSObjectProtocol?
    private var isSyncingFontSettings = false

    @Published var fontSize: CGFloat = FontSettings.load(FontSettings.fontSizeKey, fallback: 15, range: 9...48) {
        didSet { guard !isSyncingFontSettings else { return }; FontSettings.save(fontSize, FontSettings.fontSizeKey) }
    }
    @Published var hanziFontSize: CGFloat = FontSettings.load(FontSettings.hanziFontSizeKey, fallback: 26, range: 14...48) {
        didSet { guard !isSyncingFontSettings else { return }; FontSettings.save(hanziFontSize, FontSettings.hanziFontSizeKey) }
    }
    @Published var latinFontSize: CGFloat = FontSettings.load(FontSettings.latinFontSizeKey, fallback: 13, range: 9...24) {
        didSet { guard !isSyncingFontSettings else { return }; FontSettings.save(latinFontSize, FontSettings.latinFontSizeKey) }
    }
    @Published var areaCFontSize: CGFloat = FontSettings.load(FontSettings.areaCFontSizeKey, fallback: 15, range: 10...32) {
        didSet { guard !isSyncingFontSettings else { return }; FontSettings.save(areaCFontSize, FontSettings.areaCFontSizeKey) }
    }

    private func syncFontSettingsFromDefaults() {
        isSyncingFontSettings = true
        defer { isSyncingFontSettings = false }
        let loadedFontSize = FontSettings.load(FontSettings.fontSizeKey, fallback: 15, range: 9...48)
        let loadedHanzi = FontSettings.load(FontSettings.hanziFontSizeKey, fallback: 26, range: 14...48)
        let loadedLatin = FontSettings.load(FontSettings.latinFontSizeKey, fallback: 13, range: 9...24)
        let loadedAreaC = FontSettings.load(FontSettings.areaCFontSizeKey, fallback: 15, range: 10...32)
        if fontSize != loadedFontSize { fontSize = loadedFontSize }
        if hanziFontSize != loadedHanzi { hanziFontSize = loadedHanzi }
        if latinFontSize != loadedLatin { latinFontSize = loadedLatin }
        if areaCFontSize != loadedAreaC { areaCFontSize = loadedAreaC }
    }

    var speechRate: Double {
        get { PhraseStore.shared.speechRate }
        set { PhraseStore.shared.speechRate = newValue }
    }
    @Published var speechState: SpeechState = .idle
    struct MicPronunciationSegment: Identifiable, Equatable {
        let id = UUID()
        let substring: String
        let range: NSRange
        let confidence: Float
        let alternatives: [String]
        let isFinal: Bool

        var isLowConfidence: Bool {
            // Evaluate live partial segments too: HT cancels the task on stop, so a
            // "final" result often never arrives. macOS may report confidence==0.0
            // even when it surfaces competing homophone candidates.
            (confidence > 0 && confidence < 0.75) || alternatives.count > 1
        }
    }

    @Published var areaASpeechHighlightRange: NSRange?
    @Published var micPronunciationSegments: [MicPronunciationSegment] = []
    @Published var areaBSpeechHighlightRange: NSRange?
    @Published var permissionErrorMessage: String?
    @Published var showNotesInput: Bool = false
    @Published var notes: String = ""

    // Toggle for character-level breakdown vs compound-level
    @Published var breakdownToCharacters: Bool = true {
        didSet {
            updateAnalysisAreaC()
        }
    }

    @Published var selectedAnalysisLanguages: Set<String> = ["pinyin", "en"] {
        didSet {
            updateAnalysisAreaC()
        }
    }
    
    @Published var activePlaylist: [SavedPhrase] = []
    @Published var activePlaylistIndex: Int = 0

    func loadPlaylistPhrase(at index: Int) {
        guard index >= 0 && index < activePlaylist.count else { return }
        activePlaylistIndex = index
        replaceAreaA(activePlaylist[index].hanzi)
    }

    // MARK: - Chunk step mode (←/→ in HT Main while Area A is not being edited)

    /// Index of the chunk currently being stepped through; nil when step
    /// mode is off. Entering with → starts at the first chunk, with ← at the
    /// last. Position is deliberately not remembered after exit.
    @Published var chunkStepIndex: Int?
    @Published var chunkStepTotal: Int = 0

    /// Bumped on every step press, even when clamped at an end, so views can
    /// re-scroll to the current chunk when the index itself does not move.
    private(set) var chunkStepPulse = 0

    var isChunkStepModeActive: Bool { chunkStepIndex != nil }

    private func setChunkStepState(index: Int?, total: Int) {
        chunkStepIndex = index
        chunkStepTotal = total
        WindowLinkState.shared.setChunkStepActive(index != nil, windowID: windowID)
    }

    func exitChunkStepMode() {
        guard chunkStepIndex != nil else { return }
        setChunkStepState(index: nil, total: 0)
        areaASpeechHighlightRange = nil
        SpeechSynthesisService.shared.stopCurrentPlayback()
    }

    private struct ChunkStepItem {
        let text: String
        let range: NSRange
    }

    /// Reused word tokenizer for compound-level chunk stepping.
    private let chunkStepTokenizer = NLTokenizer(unit: .word)

    /// Compound-level chunks of Area A (the same tokenizer boundaries used by
    /// Area C), as UTF-16 ranges in Area A. Punctuation-only tokens are
    /// skipped: they carry no speech of their own.
    private func chunkStepItems() -> [ChunkStepItem] {
        let text = areaA
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }

        let tokenizer = chunkStepTokenizer
        tokenizer.string = text
        let language: NLLanguage?
        switch sourceLanguage.lowercased().prefix(2) {
        case "zh": language = .simplifiedChinese
        case "en": language = .english
        case "fi": language = NLLanguage(rawValue: "fi")
        case "ru": language = .russian
        case "sv": language = NLLanguage(rawValue: "sv")
        default: language = nil
        }
        if let language { tokenizer.setLanguage(language) }

        var items: [ChunkStepItem] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { tokenRange, _ in
            let token = String(text[tokenRange])
            if Self.chunkStepTokenHasSpeech(token) {
                let location = tokenRange.lowerBound.utf16Offset(in: text)
                let length = tokenRange.upperBound.utf16Offset(in: text) - location
                items.append(ChunkStepItem(text: token, range: NSRange(location: location, length: length)))
            }
            return true
        }
        return items
    }

    private static func chunkStepTokenHasSpeech(_ token: String) -> Bool {
        token.unicodeScalars.contains {
            CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)
        }
    }

    /// Index into `areaC` of the token for the chunk currently being stepped,
    /// or nil when step mode is off or Area C does not line up exactly with
    /// Area A. The exact-sequence check means stale analysis (still catching
    /// up after a phrase load) simply shows no highlight instead of a wrong
    /// row.
    var chunkStepAreaCTokenIndex: Int? {
        chunkStepAreaCIndex(forTokenTexts: areaC.map(\.text))
    }

    /// Russian counterpart of `chunkStepAreaCTokenIndex`, for `russianAreaC`.
    var chunkStepRussianAreaCTokenIndex: Int? {
        chunkStepAreaCIndex(forTokenTexts: russianAreaC.map(\.surface))
    }

    private func chunkStepAreaCIndex(forTokenTexts texts: [String]) -> Int? {
        guard let stepIndex = chunkStepIndex else { return nil }
        let stepTexts = chunkStepItems().map(\.text)
        guard stepTexts.indices.contains(stepIndex) else { return nil }

        let meaningful = texts.enumerated().filter { Self.chunkStepTokenHasSpeech($0.element) }
        guard meaningful.map(\.element) == stepTexts else { return nil }
        return meaningful[stepIndex].offset
    }

    /// Moves one chunk backward/forward and speaks only that chunk. The
    /// highlight is set directly to the chunk's exact range and stays after
    /// the short utterance finishes — no sweep timing is involved.
    func stepChunk(direction: Int) {
        guard captureMode == .idle else { return }
        let items = chunkStepItems()
        guard !items.isEmpty else {
            exitChunkStepMode()
            return
        }

        // A playing PV playlist must pause before HT Main speaks; PV handles
        // this command synchronously by pausing its playback task in place.
        NotificationCenter.default.post(
            name: Notification.Name("HTRemoteCommand"),
            object: "STOP_PLAYLIST_FOR_STEP"
        )

        let index: Int
        if let current = chunkStepIndex {
            index = direction >= 0
                ? min(current + 1, items.count - 1)
                : max(current - 1, 0)
        } else {
            index = direction >= 0 ? 0 : items.count - 1
        }
        setChunkStepState(index: index, total: items.count)
        chunkStepPulse &+= 1

        let item = items[index]
        // Stop first so re-stepping onto the same chunk replays it instead of
        // tripping speak()'s same-text toggle-stop.
        SpeechSynthesisService.shared.stopCurrentPlayback()
        areaASpeechHighlightRange = item.range
        SpeechSynthesisService.shared.speak(
            text: item.text,
            language: sourceLanguage,
            rate: speechRate,
            voiceIdentifier: voiceIdentifier(for: sourceLanguage)
        )
    }

    func speakAreaA() {
        // Continuous playback leaves step mode behind.
        exitChunkStepMode()
        areaASpeechHighlightRange = nil
        SpeechSynthesisService.shared.speak(
            text: areaA,
            language: sourceLanguage,
            rate: speechRate,
            voiceIdentifier: voiceIdentifier(for: sourceLanguage),
            onSpeechRange: { [weak self] range in
                self?.areaASpeechHighlightRange = range
            },
            onComplete: { [weak self] in
                self?.areaASpeechHighlightRange = nil
            }
        )
    }

    @Published var isAITranslationInProgress = false
    @Published var aiTranslationErrorMessage: String?
    /// Set when on-device translation fails because the OS lacks the language
    /// pack. Drives the "Download pack" button in Area B. No cloud involved.
    @Published var translationPackIssue: TranslationPackIssue?
    /// Last known server-side free-model quota (from GET /api/v1/key or a
    /// 429's headers), e.g. "free-model quota 45/50 left, resets 02:00
    /// local". Shown in the sparkles tooltip; refreshed after every manual
    /// AI press (key-info reads never count against the limit).
    @Published var openRouterQuotaSummary: String?
    /// True only while Area B still shows the exact result of the last AI
    /// translation. Any Area B change (offline retranslation, manual edit,
    /// swap, clear) resets it via areaB's didSet.
    @Published var areaBIsAITranslation = false

    /// One-time manual AI translation of the current Area A into Area B.
    /// Deliberately not a mode: nothing calls this automatically, results
    /// are cached by the service, and a stale result (Area A changed during
    /// the request) is discarded instead of overwriting newer text.
    func aiTranslateAreaBOnce() {
        guard !isAITranslationInProgress else { return }
        let snapshot = areaA
        guard !snapshot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        let source = sourceLanguage
        let target = targetLanguage
        let normalizedSource = String(source.split(separator: "-").first ?? "").lowercased()
        let normalizedTarget = String(target.split(separator: "-").first ?? "").lowercased()
        guard normalizedSource != normalizedTarget else { return }

        let revision = translationRevision
        let offlineSnapshot = areaB
        isAITranslationInProgress = true
        aiTranslationErrorMessage = nil

        Task { @MainActor in
            defer { isAITranslationInProgress = false }
            do {
                let result = try await OpenRouterTranslationService.shared.translateOnce(
                    text: snapshot,
                    from: source,
                    to: target
                )
                // The HTTP exchange is over either way — refresh the quota
                // counter even if this result ends up discarded below.
                refreshOpenRouterQuota()
                guard revision == translationRevision, areaA == snapshot else { return }
                logIdiomPairIfNeeded(
                    sourceText: snapshot,
                    sourceLanguage: source,
                    offline: offlineSnapshot,
                    ai: result,
                    targetLanguage: target
                )
                areaB = result
                // didSet above clears the flag on assignment; set it after
                // so the badge reflects this exact AI result.
                areaBIsAITranslation = true
            } catch {
                refreshOpenRouterQuota()
                guard revision == translationRevision else { return }
                aiTranslationErrorMessage = error.localizedDescription
            }
        }
    }

    /// Fire-and-forget metadata read of the server-side free-model quota
    /// (GET /api/v1/key). Key-info reads are free and never count against
    /// the limit, so this runs after every AI attempt — even ones that
    /// later get discarded for a stale revision — without holding up the
    /// translating spinner.
    func refreshOpenRouterQuota() {
        Task { @MainActor [weak self] in
            guard let summary = await OpenRouterTranslationService.shared.refreshQuotaSummary() else { return }
            self?.openRouterQuotaSummary = summary
        }
    }

    /// Auto-logs offline-vs-AI pairs that differ wildly (idioms, slang)
    /// into Notes as a personal idiom dictionary. Near-identical results
    /// are not logged, and each distinct pair is logged once.
    func logIdiomPairIfNeeded(
        sourceText: String,
        sourceLanguage: String,
        offline: String,
        ai: String,
        targetLanguage: String
    ) {
        let offlineText = offline.trimmingCharacters(in: .whitespacesAndNewlines)
        let aiText = ai.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !offlineText.isEmpty, offlineText != aiText else { return }
        guard Self.textDifferenceRatio(offlineText, aiText) >= 0.35 else { return }

        let offlineLine = "Offline: \(offlineText)"
        let aiLine = "AI: \(aiText)"
        guard !(notes.contains(offlineLine) && notes.contains(aiLine)) else { return }

        let date = Date.now.formatted(date: .abbreviated, time: .shortened)
        let block = """
        --- HT idiom pair \(date) ---
        \(sourceLanguage): \(sourceText)
        \(offlineLine)
        \(aiLine) (\(targetLanguage))
        """
        let separator = notes.isEmpty ? "" : (notes.hasSuffix("\n") ? "\n" : "\n\n")
        notes += separator + block + "\n"
    }

    static func textDifferenceRatio(_ lhs: String, _ rhs: String) -> Double {
        let left = Array(lhs.lowercased())
        let right = Array(rhs.lowercased())
        let maxLength = max(left.count, right.count)
        guard maxLength > 0 else { return 0 }

        var previous = Array(0...right.count)
        var current = Array(repeating: 0, count: right.count + 1)
        for i in 1...left.count {
            current[0] = i
            for j in 1...right.count {
                let cost = left[i - 1] == right[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return Double(previous[right.count]) / Double(maxLength)
    }

    func speakAreaB() {
        areaBSpeechHighlightRange = nil
        SpeechSynthesisService.shared.speak(
            text: areaB,
            language: targetLanguage,
            rate: speechRate,
            voiceIdentifier: voiceIdentifier(for: targetLanguage),
            onSpeechRange: { [weak self] range in
                self?.areaBSpeechHighlightRange = range
            },
            onComplete: { [weak self] in
                self?.areaBSpeechHighlightRange = nil
            }
        )
    }
    
    enum AudioCaptureMode: Equatable {
        case idle
        case microphone
        case systemAudio(AudioProcess?)
    }

    @Published var captureMode: AudioCaptureMode = .idle

    var isMicActive: Bool { captureMode == .microphone }
    var isSystemAudioActive: Bool {
        if case .systemAudio = captureMode { return true }
        return false
    }

    @Published var recentAreaAPhrases: [String] = []
    var areaAHistoryBrowseIndex: Int?

    func recordAreaAHistory(_ phrase: String? = nil) {
        let completedPhrase = (phrase ?? areaA).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !completedPhrase.isEmpty else { return }

        recentAreaAPhrases.removeAll { $0 == completedPhrase }
        recentAreaAPhrases.insert(completedPhrase, at: 0)
        recentAreaAPhrases = Array(recentAreaAPhrases.prefix(5))
        areaAHistoryBrowseIndex = nil
    }

    func loadCapturedPhraseIntoAreaA(_ phrase: String) {
        // Preserve a typed draft that is about to be replaced, then record the
        // Option+§ capture immediately as a completed phrase.
        recordAreaAHistory()
        replaceAreaA(phrase)
        recordAreaAHistory(phrase)
    }

    func restoreAreaAHistoryPhrase(_ phrase: String) {
        guard let index = recentAreaAPhrases.firstIndex(of: phrase) else { return }
        replaceAreaA(phrase)
        areaAHistoryBrowseIndex = index
    }

    /// Positive directions move toward older phrases; negative moves newer.
    func browseAreaAHistory(direction: Int) {
        guard captureMode == .idle, !recentAreaAPhrases.isEmpty else { return }

        let currentIndex = areaAHistoryBrowseIndex ?? recentAreaAPhrases.firstIndex(of: areaA)
        let targetIndex: Int
        if let currentIndex {
            let candidate = currentIndex + direction
            guard recentAreaAPhrases.indices.contains(candidate) else { return }
            targetIndex = candidate
        } else {
            guard direction > 0 else { return }
            targetIndex = 0
        }

        replaceAreaA(recentAreaAPhrases[targetIndex])
        areaAHistoryBrowseIndex = targetIndex
    }

    func stopListening() {
        let wasCapturing = captureMode != .idle
        // Invalidate any transcript block already queued on the main queue.
        // Without this, a result from the session being stopped can run after
        // Clear/stop and repopulate Area A with older speech.
        dictationSessionID = UUID()
        SpeechRecognitionService.shared.stopListening()
        captureMode = .idle
        speechState = .idle
        if wasCapturing {
            recordAreaAHistory()
        }
    }

    func toggleMicrophone() {
        exitChunkStepMode()
        if isMicActive {
            stopListening()
        } else {
            permissionErrorMessage = nil
            if isSystemAudioActive { stopListening() }

            let context = dictationContext()
            let sessionID = UUID()
            let usesSpaces = !sourceLanguage.lowercased().hasPrefix("zh")
            dictationSessionID = sessionID
            micPronunciationSegments = []
            installDictationCallbacks(
                sessionID: sessionID,
                context: context,
                usesSpaces: usesSpaces,
                sourceName: "Microphone",
                capturesPronunciation: true
            )

            Task {
                if await ensureMicrophonePermissions() {
                    do {
                        SpeechRecognitionService.shared.updateLocale(for: self.sourceLanguage)
                        try SpeechRecognitionService.shared.startListening(baseText: "")
                        captureMode = .microphone
                        speechState = .recording
                    } catch {
                        permissionErrorMessage = "Could not start microphone listening: \(error.localizedDescription)"
                        stopListening()
                    }
                }
            }
        }
    }

    func toggleSystemAudio() {
        exitChunkStepMode()
        if isSystemAudioActive {
            stopListening()
        } else {
            guard let process = defaultSystemAudioProcess() else { return }
            selectAndStartSystemAudio(process: process)
        }
    }

    /// Safari's WebKit GPU helper carries YouTube audio in Safari. Prefer it for
    /// the waveform button unless the user has explicitly chosen another source.
    func defaultSystemAudioProcess() -> AudioProcess? {
        if let selectedProcess { return selectedProcess }

        let processes = processController.processes
        return processes.first { $0.name == Self.preferredSystemAudioProcessName }
            ?? processes.first
    }

    func selectAndStartSystemAudio(process: AudioProcess) {
        selectedProcess = process
        if captureMode != .idle { stopListening() }

        let context = dictationContext()
        let sessionID = UUID()
        let usesSpaces = !sourceLanguage.lowercased().hasPrefix("zh")
        dictationSessionID = sessionID
        micPronunciationSegments = []
        installDictationCallbacks(
            sessionID: sessionID,
            context: context,
            usesSpaces: usesSpaces,
            sourceName: "System audio",
            capturesPronunciation: false
        )

        Task {
            if await ensureSystemAudioPermissions() {
                do {
                    SpeechRecognitionService.shared.updateLocale(for: self.sourceLanguage)
                    try SpeechRecognitionService.shared.startListening(fromSystemAudioOf: process, baseText: "")
                    captureMode = .systemAudio(process)
                    speechState = .recording
                } catch {
                    stopListening()
                }
            }
        }
    }

    let audioCapturePermission = AudioRecordingPermission()

    @Published var areaA: String = "" {
        didSet {
            if areaA != oldValue { areaAHistoryBrowseIndex = nil }
            if areaA != oldValue { areaASpeechHighlightRange = nil }
            // Any replacement (typing, PV playlist load, history browse)
            // ends step mode: its chunks belonged to the old text.
            if areaA != oldValue { exitChunkStepMode() }

            // Clearing the recording also clears Area A, but must not implicitly
            // erase the separately useful Area B or analysis output.
            if isClearingRecording {
                invalidateCurrentTranslationRequest()
                isAreaBTranslationInProgress = false
                return
            }
            if isSwapping && !enableBrokenPhoneSwap { return }
            let trimmed = areaA.trimmingCharacters(in: .whitespacesAndNewlines)
            let oldTrimmed = oldValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed != oldTrimmed || areaA.contains("\n") != oldValue.contains("\n") else { return }

            invalidateCurrentTranslationRequest()
            guard !trimmed.isEmpty else {
                areaB = ""
                areaC = []
                russianAreaC = []
                isAreaBTranslationInProgress = false
                analysisTranslationIssue = nil
                return
            }

            if let detected = areaA.dominantSourceLanguage(preferring: sourceLanguage),
               detected != sourceLanguage {
                sourceLanguage = detected
            }

            scheduleTranslation()
        }
    }

    /// Last caret/selection the user placed in Area A. `NSNotFound` means the
    /// user has not placed it yet, so dictation appends at the end (the old
    /// behaviour) rather than guessing position 0.
    var areaASelection = NSRange(location: NSNotFound, length: 0)

    /// Bumped for every dictation session. A queued main-queue transcript block
    /// compares against it, so results from a stopped session cannot land in
    /// Area A after Clear or after a new recording has started.
    var dictationSessionID = UUID()

    @Published var areaB: String = "" {
        didSet {
            if areaB != oldValue {
                areaBSpeechHighlightRange = nil
                areaBIsAITranslation = false
            }
        }
    }

    @Published var isAreaBTranslationInProgress = false
    @Published var isAreaCAnalysisInProgress = false
    /// Kept in sync with Area C's visibility by ContentView. While hidden the
    /// analyser is skipped (it is the expensive part of a long transcript);
    /// translation into Area B still runs. Showing Area C triggers one refresh.
    @Published var isAreaCVisible = true
    @Published var areaC: [ChineseToken] = []
    @Published var russianAreaC: [RussianWordAnalysis] = []
    @Published var analysisTranslationIssue: String?
    var isClearingRecording = false

    @Published var sourceLanguage = "zh" {
        didSet {
            if isSwapping && !enableBrokenPhoneSwap { return }
            invalidateCurrentTranslationRequest()
            scheduleTranslation()
        }
    }

    @Published var targetLanguage = "en" {
        didSet {
            if isSwapping && !enableBrokenPhoneSwap { return }
            invalidateCurrentTranslationRequest()
            scheduleTranslation()
        }
    }

    @Published var analysisLanguage = "en" {
        didSet {
            invalidateCurrentTranslationRequest()
            scheduleTranslation()
        }
    }

    let supportedLanguages = [
        ("🇨🇳 Chinese", "zh"),
        ("🇬🇧 English", "en"),
        ("🇫🇮 Finnish", "fi"),
        ("🇷🇺 Russian", "ru"),
        ("🇸🇪 Swedish", "sv")
    ]
    
    var translationRevision = 0
    /// Kept separate from `translationRevision` so a manual Area C refresh can
    /// run — or be superseded — without cancelling an in-flight translation.
    var analysisRevision = 0
    var translationDebounceTask: Task<Void, Never>?

    func invalidateCurrentTranslationRequest() {
        translationRevision &+= 1
        analysisRevision &+= 1
        translationDebounceTask?.cancel()
        translationDebounceTask = nil
        isAreaCAnalysisInProgress = false
    }

    /// Live speech changes Area A many times per second. On-device translation is
    /// fast but not free, so let the phrase settle before starting a request.
    func scheduleTranslation() {
        translationDebounceTask?.cancel()
        translationDebounceTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            await translate()
        }
    }

    let translator = TranslatorService.shared
    let analyser = ChineseAnalysisService.shared

    func updateAnalysisAreaC() {
        invalidateCurrentTranslationRequest()
        scheduleTranslation()
    }

    /// True when Area C has something it can analyze: Chinese characters in
    /// either area, or Cyrillic when Russian is the source language.
    var canRefreshAreaCAnalysis: Bool {
        if normalizedSourceLanguage == "ru" {
            return areaA.containsCyrillicCharacters || areaB.containsCyrillicCharacters
        }
        return areaA.containsChineseCharacters || areaB.containsChineseCharacters
    }

    /// Re-runs the Area C analysis without touching Area B. Analysis normally
    /// rides on the tail of a translation, so it is skipped when the text
    /// arrives some other way — for example a plain A/B swap, which is
    /// deliberately lossless and does not translate. This analyzes whichever
    /// side holds Chinese (Area A wins a tie), or Russian when that is the
    /// source language.
    func refreshAreaCAnalysis() {
        guard isAreaCVisible else { return }
        analysisRevision &+= 1
        let revision = analysisRevision
        isAreaCAnalysisInProgress = false
        analysisTranslationIssue = nil

        if normalizedSourceLanguage == "ru" {
            let russianText = areaA.containsCyrillicCharacters
                ? areaA
                : (areaB.containsCyrillicCharacters ? areaB : nil)
            guard let russianText else { return }
            isAreaCAnalysisInProgress = true
            let hints = RussianNLHints.hints(for: russianText)
            russianAreaC = RussianGrammarAnalyzer.analyze(russianText, hints: hints)
            areaC = []
            if revision == analysisRevision {
                isAreaCAnalysisInProgress = false
            }
            return
        }

        guard let chineseText = areaA.containsChineseCharacters
            ? areaA
            : (areaB.containsChineseCharacters ? areaB : nil),
            !selectedAnalysisLanguages.isEmpty
        else { return }

        Task { @MainActor in
            await analyseChinese(chineseText, revision: revision)
        }
    }

    var normalizedSourceLanguage: String {
        sourceLanguage.split(separator: "-").first.map(String.init) ?? sourceLanguage
    }

    var isSwapping = false
}
