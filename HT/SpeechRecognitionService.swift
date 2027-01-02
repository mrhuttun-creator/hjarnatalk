import Foundation
import AVFoundation
import Speech

struct MicPronunciationObservation: Equatable {
    let substring: String
    let range: NSRange
    let confidence: Float
    let alternatives: [String]
    let isFinal: Bool
}

final class SpeechRecognitionService {
    static let shared = SpeechRecognitionService()
    
    // Callback to pass recognized live text back to the active view
    var onTranscriptUpdated: ((String) -> Void)?
    var onTranscript: ((String, Bool) -> Void)?
    var onPronunciationUpdated: (([MicPronunciationObservation], Bool) -> Void)?
    var onError: ((Error) -> Void)?

    private let audioEngine = AVAudioEngine()

    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?

    private(set) var isListening = false

    private var activeAudioSource: AudioSource = .microphone
    private var activeSessionID: UUID?
    private var activeContextualHints: [String] = []
    
    // Explicit tracking flag to prevent orphaned taps and engine crashes
    private var microphoneTapInstalled = false

    private var systemAudioConverter: AVAudioConverter?
    private var hasLoggedFirstSystemAudioBuffer = false
    private var systemAudioBufferCount = 0
    private var largestSystemAudioPeak: Float = 0
    
    private var baseTranscript: String = ""
    // Accumulates finalized utterances when the on-device recognizer resets
    // bestTranscription.formattedString after short pauses within one task.
    private var committedUtterances: String = ""
    
    init(locale: Locale = Locale(identifier: "zh-CN")) {
        speechRecognizer = SFSpeechRecognizer(locale: locale)
    }

    // MARK: - Configuration & Locale Management

    func updateLocale(for languageCode: String) {
        let identifier: String
        switch languageCode.lowercased() {
        case "zh", "zh-cn":
            identifier = "zh-CN"
        case "en", "en-us":
            identifier = "en-US"
        case "ru", "ru-ru":
            identifier = "ru-RU"
        case "fi", "fi-fi":
            identifier = "fi-FI"
        case "sv", "sv-se":
            identifier = "sv-SE"
        default:
            identifier = languageCode
        }
        speechRecognizer = SFSpeechRecognizer(locale: Locale(identifier: identifier))
    }

    func requestAuthorization(
        completion: @escaping (SFSpeechRecognizerAuthorizationStatus) -> Void
    ) {
        SFSpeechRecognizer.requestAuthorization { status in
            DispatchQueue.main.async {
                completion(status)
            }
        }
    }

    // MARK: - Start / Stop / Reset Overloads

    func startListening(baseText: String = "", contextualHints: [String] = []) throws {
        try startListening(
            from: .microphone,
            process: nil,
            baseText: baseText,
            contextualHints: contextualHints
        )
    }

    func startListening(
        fromSystemAudioOf process: AudioProcess,
        baseText: String = "",
        contextualHints: [String] = []
    ) throws {
        try startListening(
            from: .system,
            process: process,
            baseText: baseText,
            contextualHints: contextualHints
        )
    }

    // MARK: - Robust Universal Stop

    func stopListening() {
        // 1. Immediately invalidate session so lingering async blocks drop out
        activeSessionID = nil
        isListening = false

        // 2. Unconditionally tear down the microphone engine and input tap
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        if microphoneTapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            microphoneTapInstalled = false
        }

        // 3. Unconditionally tear down system audio capture
        SystemAudioCaptureService.shared.stopCapture()
        SystemAudioCaptureService.shared.onBuffer = nil

        // 4. Clean up request and tasks
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil

        systemAudioConverter = nil
        activeContextualHints = []
        baseTranscript = ""
        committedUtterances = ""
    }

    // MARK: - Atomic State Transition & Startup

    private func startListening(
        from source: AudioSource,
        process: AudioProcess?,
        baseText: String,
        contextualHints: [String]
    ) throws {
        // --- Universal Teardown Invariant ---
        activeSessionID = nil
        recognitionTask?.cancel()
        recognitionTask = nil

        if audioEngine.isRunning {
            audioEngine.stop()
        }
        if microphoneTapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            microphoneTapInstalled = false
        }

        SystemAudioCaptureService.shared.stopCapture()
        SystemAudioCaptureService.shared.onBuffer = nil

        // --- Session Setup ---
        committedUtterances = ""
        self.activeContextualHints = contextualHints
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        self.baseTranscript = baseText.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let speechRecognizer, speechRecognizer.isAvailable else {
            throw NSError(
                domain: "SpeechRecognitionService",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Speech recognition is unavailable for the selected language."]
            )
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        // Prefer the on-device engine (closer to macOS Dictation, local/offline,
        // and more willing to revise partial hypotheses) when the locale supports it.
        if speechRecognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        if !self.activeContextualHints.isEmpty {
            request.contextualStrings = self.activeContextualHints // Phrase Vault hints applied safely here
        }

        recognitionRequest = request
        activeAudioSource = source
        
        let sessionID = UUID()
        activeSessionID = sessionID

        recognitionTask = speechRecognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self = self else { return }
            guard self.activeSessionID == sessionID else { return }

            self.handleSpeechResult(result: result, error: error)
        }

        // --- Start Desired Source with Rollback Protection ---
        do {
            switch source {
            case .microphone:
                            let inputNode = audioEngine.inputNode
                            let recordingFormat = inputNode.outputFormat(forBus: 0)

                            let sessionIDForTap = sessionID // Capture locally for the tap closure
                            inputNode.installTap(onBus: 0, bufferSize: 1024, format: recordingFormat) { [weak self] buffer, _ in
                                guard let self = self else { return }
                                guard self.activeSessionID == sessionIDForTap else { return }
                                self.recognitionRequest?.append(buffer)
                            }
                            microphoneTapInstalled = true

                            audioEngine.prepare()
                            try audioEngine.start()
            case .system:
                guard let process else {
                    throw NSError(
                        domain: "SpeechRecognitionService",
                        code: 3,
                        userInfo: [NSLocalizedDescriptionKey: "No system audio process was selected."]
                    )
                }

                hasLoggedFirstSystemAudioBuffer = false
                systemAudioBufferCount = 0
                largestSystemAudioPeak = 0
                systemAudioConverter = nil

                SystemAudioCaptureService.shared.onBuffer = { [weak self] buffer in
                    guard let self else { return }
                    guard self.activeSessionID == sessionID else { return }

                    guard let monoFormat = AVAudioFormat(
                        commonFormat: .pcmFormatFloat32,
                        sampleRate: buffer.format.sampleRate,
                        channels: 1,
                        interleaved: false
                    ) else { return }

                    if self.systemAudioConverter == nil || self.systemAudioConverter?.inputFormat != buffer.format {
                        self.systemAudioConverter = AVAudioConverter(from: buffer.format, to: monoFormat)
                    }

                    guard let converter = self.systemAudioConverter else { return }

                    let capacity = AVAudioFrameCount(Double(buffer.frameLength) * (monoFormat.sampleRate / buffer.format.sampleRate))
                    guard let convertedBuffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: capacity) else { return }

                    var conversionError: NSError?
                    let inputBlock: AVAudioConverterInputBlock = { _, outStatus in
                        outStatus.pointee = .haveData
                        return buffer
                    }

                    converter.convert(to: convertedBuffer, error: &conversionError, withInputFrom: inputBlock)

                    if conversionError == nil && convertedBuffer.frameLength > 0 {
                        self.recognitionRequest?.append(convertedBuffer)
                    }
                }
                try SystemAudioCaptureService.shared.startCapture(for: process)
            }

            isListening = true
        } catch {
            stopListening()
            throw error
        }
    }

    // MARK: - Central Result & Error Router

    private func handleSpeechResult(result: SFSpeechRecognitionResult?, error: Error?) {
        if let result = result {
            let rawTranscript = result.bestTranscription.formattedString
            let transcript = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            // Segment ranges are relative to the raw formattedString; our transcript
            // is trimmed before insertion, so compensate for the leading trim.
            let leadingTrimUTF16: Int = {
                guard let range = rawTranscript.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.inverted) else { return 0 }
                return (rawTranscript[..<range.lowerBound] as NSString).length
            }()

            if activeAudioSource == .microphone {
                let observations: [MicPronunciationObservation] = result.bestTranscription.segments.map { segment in
                    var seen = Set<String>()
                    let alternatives = ([segment.substring] + segment.alternativeSubstrings)
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .filter { seen.insert($0).inserted }
                    let rawRange = segment.substringRange
                    let adjustedLocation = max(0, rawRange.location - leadingTrimUTF16)
                    let adjustedRange = NSRange(location: adjustedLocation, length: rawRange.length)
                    return MicPronunciationObservation(
                        substring: segment.substring,
                        range: adjustedRange,
                        confidence: segment.confidence,
                        alternatives: Array(alternatives.prefix(3)),
                        isFinal: result.isFinal
                    )
                }
                #if DEBUG
                if result.isFinal || observations.count <= 12 {
                    let summary = observations.prefix(12).map { obs in
                        let alts = obs.alternatives.dropFirst().joined(separator: "|")
                        return "\(obs.substring)[c=\(String(format: "%.2f", obs.confidence)) a=\(alts.isEmpty ? "-" : alts) f=\(obs.isFinal)]"
                    }.joined(separator: " ")
                    print("[HTMicPronunciation] final=\(result.isFinal) segments=\(observations.count) \(summary)")
                }
                #endif
                self.onPronunciationUpdated?(observations, result.isFinal)
            } else {
                self.onPronunciationUpdated?([], result.isFinal)
            }

            if !transcript.isEmpty {
                // On-device recognition may reset formattedString on short
                // pauses (result.isFinal == true) inside one recognitionTask.
                // Keep prior finalized utterances so Area A accumulates.
                let separator = speechRecognizer?.locale.identifier.hasPrefix("zh") == true ? "" : " "
                let fullTranscript = committedUtterances.isEmpty
                    ? transcript
                    : "\(committedUtterances)\(separator)\(transcript)"
                self.onTranscript?(fullTranscript, result.isFinal)
                if result.isFinal {
                    committedUtterances = fullTranscript
                }

                self.onTranscriptUpdated?(self.baseTranscript.isEmpty ? transcript : "\(self.baseTranscript) \(transcript)")
            }
        }

        if let error = error {
            let nsError = error as NSError
            if self.isListening && (nsError.code == 216 || nsError.code == 1110 || nsError.code == 203) {
                return
            }

            self.isListening = false
            self.activeSessionID = nil
            self.onError?(error)

            if self.activeAudioSource == .system || self.activeAudioSource == .microphone {
                SystemAudioCaptureService.shared.stopCapture()
                SystemAudioCaptureService.shared.onBuffer = nil
                if audioEngine.isRunning {
                    audioEngine.stop()
                }
                if microphoneTapInstalled {
                    audioEngine.inputNode.removeTap(onBus: 0)
                    microphoneTapInstalled = false
                }
            }
        }
    }
}
