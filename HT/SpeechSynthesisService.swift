import AVFoundation
import NaturalLanguage

typealias VoiceIdentifierProvider = () -> String?

final class SpeechSynthesisService: NSObject, AVSpeechSynthesizerDelegate {

    static let shared = SpeechSynthesisService()

    private let synthesizer = AVSpeechSynthesizer()
    private var activeUtterance: AVSpeechUtterance?
    private var activeCompletionHandler: (() -> Void)?
    private var activeSpeechRangeHandler: ((NSRange?) -> Void)?
    private var activeSpeechRangeOffset = 0
    private var activeSpeechText = ""
    private var activeSpeechLength = 0
    private var activeUsesWordSnapping = false
    private var activeWordRanges: [NSRange] = []
    private var activeUsesTimerSweep = false
    private var sweepTokens: [NSRange] = []
    private var sweepCumulative: [TimeInterval] = []
    private var sweepStartDate = Date()
    private var sweepLastIndex = -1
    private var highlightTimer: DispatchSourceTimer?
    private var activePlaybackOwnerID: UUID?

    /// Punctuation and spaces that may trail a Chinese utterance chunk. AVFoundation
    /// often omits these from its speech ranges, which makes the highlight jump.
    private static let highlightPaddingCodeUnits: Set<UInt32> = [
        0x20, 0x0A, 0x0D, 0x09,
        0xFF0C, 0x3002, 0x3001, 0xFF01, 0xFF1F, 0xFF1B, 0xFF1A,
        0x201C, 0x201D, 0x2018, 0x2019, 0xFF08, 0xFF09, 0x300A, 0x300B,
        0x2C, 0x2E, 0x21, 0x3F, 0x3B, 0x3A, 0x28, 0x29, 0x22, 0x27
    ]
    private var repeatingText: String? = nil

    private override init() {
        super.init()
        synthesizer.delegate = self
    }

    func toggleRepeat(
        text: String,
        language: String,
        rate: Double,
        voiceIdentifier: String? = nil,
        voiceProvider: VoiceIdentifierProvider? = nil,
        onSpeechRange: ((NSRange?) -> Void)? = nil
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if repeatingText == trimmed {
            // Explicit user stop to toggle off repeat
            stopCurrentPlayback()
        } else {
            repeatingText = trimmed
            playNextRepeat(
                text: trimmed,
                language: language,
                rate: rate,
                voiceIdentifier: voiceIdentifier,
                voiceProvider: voiceProvider,
                onSpeechRange: onSpeechRange
            )
        }
    }

    private func playNextRepeat(
        text: String,
        language: String,
        rate: Double,
        voiceIdentifier: String?,
        voiceProvider: VoiceIdentifierProvider?,
        onSpeechRange: ((NSRange?) -> Void)? = nil
    ) {
        guard repeatingText == text else { return }
        // A provider lets the caller choose a fresh voice for every repetition
        // (PV uses this for Chinese randomization). The fixed identifier stays
        // as the fallback for ordinary loops.
        let resolvedVoiceIdentifier = voiceProvider?() ?? voiceIdentifier
        speak(
            text: text,
            language: language,
            rate: rate,
            voiceIdentifier: resolvedVoiceIdentifier,
            onSpeechRange: onSpeechRange,
            onComplete: { [weak self] in
                guard let self = self, self.repeatingText == text else { return }
                // 0.5 second breath pause between loops
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    self.playNextRepeat(
                        text: text,
                        language: language,
                        rate: rate,
                        voiceIdentifier: voiceIdentifier,
                        voiceProvider: voiceProvider,
                        onSpeechRange: onSpeechRange
                    )
                }
            }
        )
    }

    func speak(
        text: String,
        language: String,
        rate: Double,
        voiceIdentifier: String? = nil,
        playbackOwnerID: UUID? = nil,
        onSpeechRange: ((NSRange?) -> Void)? = nil,
        onComplete: (() -> Void)? = nil
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        print("SPEAK TRACE: speak called for text: '\(trimmed)'")
        
        // If speaking a genuinely different text, clear any active loop
        if let currentRepeat = repeatingText, currentRepeat != trimmed {
            repeatingText = nil
        }
        
        guard !trimmed.isEmpty else {
            print("SPEAK TRACE: text is empty, completing immediately")
            onComplete?()
            return
        }

        // Pressing a speaker button for the text that is already speaking
        // stops it instead of restarting it from the top. Sequential
        // playlist/explorer repetitions are unaffected: they only call
        // speak() again after the previous utterance has completed and
        // cleared the active state.
        if activeUtterance != nil, activeSpeechText == trimmed {
            print("SPEAK TRACE: same text pressed while speaking, stopping")
            stopCurrentPlayback()
            return
        }

        // Interrupt any ongoing utterance/completion without wiping repeatingText if it's part of the active repeat loop
        cancelCurrentUtteranceOnly()

        self.activeCompletionHandler = onComplete
        self.activeSpeechRangeHandler = onSpeechRange
        self.activeSpeechRangeOffset = text.prefix { $0.isWhitespace || $0.isNewline }.utf16.count
        self.activeSpeechText = trimmed
        self.activeSpeechLength = trimmed.utf16.count
        self.activePlaybackOwnerID = playbackOwnerID

        let utterance = AVSpeechUtterance(string: trimmed)
        self.activeUtterance = utterance
        
        let normalizedLang: String
        let lowerLang = language.lowercased()
        if lowerLang.contains("chin") || lowerLang.contains("zh") {
            normalizedLang = "zh-CN"
        } else if lowerLang.contains("engl") || lowerLang.contains("en") {
            normalizedLang = "en-US"
        } else if lowerLang.contains("russ") || lowerLang.contains("ru") {
            normalizedLang = "ru-RU"
        } else if lowerLang.contains("finn") || lowerLang.contains("fi") {
            normalizedLang = "fi-FI"
        } else if lowerLang.contains("swed") || lowerLang.hasPrefix("sv") {
            normalizedLang = "sv-SE"
        } else {
            normalizedLang = language
        }

        // Russian ranges are already clean. Chinese and Finnish need their chunk
        // boundaries snapped to real words; leave every other language untouched.
        let snapLanguage: NLLanguage?
        if trimmed.containsChineseCharacters {
            snapLanguage = NLLanguage(rawValue: "zh-Hans")
        } else if lowerLang.hasPrefix("fi") || lowerLang.contains("finn") {
            snapLanguage = NLLanguage(rawValue: "fi")
        } else {
            snapLanguage = nil
        }
        self.activeUsesWordSnapping = snapLanguage != nil
        self.activeWordRanges = snapLanguage.map { self.wordRanges(in: trimmed, language: $0) } ?? []
        if let snapLanguage {
            startSweep(text: trimmed, language: snapLanguage, rate: rate)
        }

        if let id = voiceIdentifier, let voice = AVSpeechSynthesisVoice(identifier: id) {
            utterance.voice = voice
        } else {
            utterance.voice = AVSpeechSynthesisVoice(language: normalizedLang)
        }
        // Scale the rate multiplier relative to AVFoundation's default speech rate and clamp safely within allowed bounds
        // Scale the rate multiplier using Float values
        let scaledRate = AVSpeechUtteranceDefaultSpeechRate * Float(rate)
        utterance.rate = max(AVSpeechUtteranceMinimumSpeechRate, min(scaledRate, AVSpeechUtteranceMaximumSpeechRate))
        print("SPEAK TRACE: calling synthesizer.speak for '\(trimmed)' with voice: \(String(describing: utterance.voice?.identifier)) and rate: \(utterance.rate)")
        synthesizer.speak(utterance)
    }

    // MARK: - Word-aligned speech highlight

    private lazy var wordTokenizer: NLTokenizer = NLTokenizer(unit: .word)

    private func wordRanges(in text: String, language: NLLanguage) -> [NSRange] {
        let tokenizer = wordTokenizer
        tokenizer.string = text
        tokenizer.setLanguage(language)
        var ranges: [NSRange] = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { tokenRange, _ in
            let start = tokenRange.lowerBound.utf16Offset(in: text)
            let end = tokenRange.upperBound.utf16Offset(in: text)
            ranges.append(NSRange(location: start, length: end - start))
            return true
        }
        return ranges
    }

    /// Some Chinese and Finnish voices emit almost no `willSpeakRange` callbacks.
    /// For those languages the highlight is driven locally instead, advancing one
    /// word at a time at a rate derived from the user's speech-rate multiplier.
    private func startSweep(text: String, language: NLLanguage, rate: Double) {
        let tokens = wordRanges(in: text, language: language)
        guard !tokens.isEmpty else { return }

        let isChinese = language.rawValue == "zh-Hans"
        // This premium Chinese voice pronounces multi-character words without
        // giving them proportionally more time. Count each word as one beat.
        let baseCharactersPerSecond: Double = isChinese ? 8.0 : 30.0
        let charactersPerSecond = max(0.2, baseCharactersPerSecond * rate)

        var cumulative: [TimeInterval] = []
        var total: TimeInterval = 0
        for token in tokens {
            let weight = isChinese ? 1 : max(1, token.length)
            total += TimeInterval(weight) / charactersPerSecond
            cumulative.append(total)
        }

        sweepTokens = tokens
        sweepCumulative = cumulative
        sweepLastIndex = -1
        // The Chinese voice begins speaking almost immediately; a lead-in here
        // left the highlight one word behind. Finnish needs a small head start.
        let leadIn: TimeInterval = language.rawValue == "zh-Hans" ? 0 : 0.15
        sweepStartDate = Date().addingTimeInterval(leadIn)
        activeUsesTimerSweep = true

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: .milliseconds(50))
        timer.setEventHandler { [weak self] in
            guard let self, self.activeUsesTimerSweep else { return }
            let elapsed = Date().timeIntervalSince(self.sweepStartDate)
            guard elapsed >= 0 else { return }

            var index = 0
            while index < self.sweepCumulative.count - 1,
                  elapsed >= self.sweepCumulative[index] {
                index += 1
            }
            guard index != self.sweepLastIndex else { return }
            self.sweepLastIndex = index
            self.publishSpeechRange(self.sweepTokens[index])
        }
        timer.resume()
        highlightTimer = timer
    }

    private func stopSweep() {
        highlightTimer?.cancel()
        highlightTimer = nil
        activeUsesTimerSweep = false
        sweepTokens = []
        sweepCumulative = []
        sweepLastIndex = -1
    }

    /// AVFoundation chunk boundaries can cut through words (Chinese skips Hanzi,
    /// Finnish splits words oddly). Snap both ends to overlapped word boundaries
    /// and absorb trailing punctuation so the highlight tracks whole words.
    private func snappedRange(from reported: NSRange) -> NSRange {
        let textLength = activeSpeechLength
        var start = min(max(0, reported.location), textLength)
        var end = min(textLength, start + max(1, reported.length))

        var firstOverlapped: NSRange?
        var lastOverlapped: NSRange?
        for token in activeWordRanges {
            let tokenEnd = token.location + token.length
            guard token.location < end && tokenEnd > start else { continue }
            if firstOverlapped == nil { firstOverlapped = token }
            lastOverlapped = token
        }

        if let firstOverlapped, firstOverlapped.location < start {
            start = firstOverlapped.location
        }
        if let lastOverlapped {
            let tokenEnd = lastOverlapped.location + lastOverlapped.length
            if tokenEnd > end && tokenEnd <= textLength { end = tokenEnd }
        }

        let nsText = activeSpeechText as NSString
        while end < textLength,
              Self.highlightPaddingCodeUnits.contains(UInt32(nsText.character(at: end))) {
            end += 1
        }

        return NSRange(location: start, length: max(1, end - start))
    }

    private func publishSpeechRange(_ range: NSRange) {
        let adjusted = NSRange(
            location: range.location + activeSpeechRangeOffset,
            length: range.length
        )
        activeSpeechRangeHandler?(adjusted)
    }

    // Explicit user stop (clears repeatingText and releases waiting completions)
    func stopCurrentPlayback() {
        repeatingText = nil
        cancelCurrentUtteranceOnly()
    }

    func stopCurrentPlayback(ifOwnedBy ownerID: UUID) {
        guard activePlaybackOwnerID == ownerID else { return }
        repeatingText = nil
        cancelCurrentUtteranceOnly()
    }

    // Internal helper to stop speech and release active completion without affecting repeatingText
    private func cancelCurrentUtteranceOnly() {
        stopSweep()
        let handler = activeCompletionHandler
        let speechRangeHandler = activeSpeechRangeHandler
        activeCompletionHandler = nil
        activeSpeechRangeHandler = nil
        activeSpeechRangeOffset = 0
        activeSpeechText = ""
        activeSpeechLength = 0
        activeUsesWordSnapping = false
        activeWordRanges = []
        activeUtterance = nil
        activePlaybackOwnerID = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        speechRangeHandler?(nil)
        handler?()
    }

    // MARK: - AVSpeechSynthesizerDelegate

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        print("DELEGATE TRACE: didFinish for '\(utterance.speechString)'")
        handleCompletion(for: utterance)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        print("DELEGATE TRACE: didCancel for '\(utterance.speechString)'")
        handleCompletion(for: utterance)
    }

    func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        willSpeakRangeOfSpeechString characterRange: NSRange,
        utterance: AVSpeechUtterance
    ) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.activeUtterance == utterance else { return }
            guard self.activeSpeechLength > 0 else { return }
            // Chinese/Finnish voices here report too few, too-late ranges.
            guard !self.activeUsesTimerSweep else { return }

            let location = min(max(0, characterRange.location), self.activeSpeechLength)
            let length = min(max(0, characterRange.length), self.activeSpeechLength - location)
            guard length > 0 else { return }

            let reported = NSRange(location: location, length: length)
            let range = self.activeUsesWordSnapping
                ? self.snappedRange(from: reported)
                : reported
            self.publishSpeechRange(range)
        }
    }

    private func handleCompletion(for utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            if self.activeUtterance == utterance {
                if self.activeUsesTimerSweep, let last = self.sweepTokens.last {
                    self.publishSpeechRange(last)
                }
                self.stopSweep()
                let handler = self.activeCompletionHandler
                let speechRangeHandler = self.activeSpeechRangeHandler
                self.activeCompletionHandler = nil
                self.activeSpeechRangeHandler = nil
                self.activeSpeechRangeOffset = 0
                self.activeSpeechText = ""
                self.activeSpeechLength = 0
                self.activeUsesWordSnapping = false
                self.activeWordRanges = []
                self.activeUtterance = nil
                self.activePlaybackOwnerID = nil
                speechRangeHandler?(nil)
                handler?()
            }
        }
    }
}
