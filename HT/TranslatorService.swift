import Foundation
import OSLog
@preconcurrency import Translation

/// On-device pack availability for a language pair. `.supported` means the OS
/// knows the pair but its translation assets are not installed yet — the
/// common cause of "Unable to Translate" right after a macOS update.
enum TranslationPackStatus: Equatable {
    case installed
    case needsDownload
    case unsupported
}

/// On-device translation through Apple's Translation framework.
///
/// This path is deliberately local: no API key, no network request, no third-party
/// quota and no possibility of a billing charge. Sessions are retained per language
/// pair so repeated speech updates reuse a warm translator.
@MainActor
final class TranslatorService {

    static let shared = TranslatorService()

    /// A cold `translationd` launch takes ~17 s, so the first request per pair gets
    /// a generous budget. Warm requests normally finish in 1-2 s but long or busy
    /// periods can still exceed the old 12 s ceiling.
    nonisolated private static let coldStartTimeout: TimeInterval = 45
    nonisolated private static let requestTimeout: TimeInterval = 20
    nonisolated private static let batchTimeout: TimeInterval = 45

    /// Long single lines take disproportionately long (a 828-character line was
    /// measured at 30 s). Translating sentence-sized chunks keeps every individual
    /// request inside its timeout without dropping any source text.
    nonisolated private static let maxChunkLength = 240

    nonisolated private static let diagnosticLogger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "HT",
        category: "TranslationDiagnostic"
    )

    private var sessions: [String: TranslationSession] = [:]
    private var warmPairs: Set<String> = []

    private init() { }

    /// Whether the OS currently has the on-device assets for this pair.
    func packStatus(from sourceLanguage: String, to targetLanguage: String) async -> TranslationPackStatus {
        let source = Locale.Language(identifier: Self.languageTag(sourceLanguage))
        let target = Locale.Language(identifier: Self.languageTag(targetLanguage))
        let status = await LanguageAvailability().status(from: source, to: target)
        switch status {
        case .installed: return .installed
        case .supported: return .needsDownload
        case .unsupported: return .unsupported
        }
    }

    func translate(
        text: String,
        from sourceLanguage: String,
        to targetLanguage: String
    ) async throws -> String {

        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            return ""
        }

        let sourceTag = Self.languageTag(sourceLanguage)
        let targetTag = Self.languageTag(targetLanguage)
        let pairKey = "\(sourceTag)|\(targetTag)"

        let source = Locale.Language(identifier: sourceTag)
        let target = Locale.Language(identifier: targetTag)

        let started = Date()
        let chunks = Self.chunks(of: trimmedText)
        var output = ""

        for chunk in chunks {
            // Live dictation supersedes old requests; stop before spending more
            // time on a phrase that is no longer current.
            try Task.checkCancellation()
            let translatedChunk = try await translateOnce(
                chunk.text,
                pairKey: pairKey,
                source: source,
                target: target,
                sourceTag: sourceTag,
                targetTag: targetTag,
                phase: "translate"
            )
            try Task.checkCancellation()
            output += translatedChunk + chunk.separator
        }

        let translatedText = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !translatedText.isEmpty else {
            throw TranslationServiceError.emptyResult
        }

        let elapsed = Date().timeIntervalSince(started)
        Self.diagnosticLogger.info("provider=Apple onDevice chunks=\(chunks.count, privacy: .public) source=\(sourceTag, privacy: .public) target=\(targetTag, privacy: .public) seconds=\(elapsed, privacy: .public)")
        return translatedText
    }

    /// Translates many short strings in a single on-device request. Used by the
    /// Chinese token analyser so one phrase does not fan out into dozens of calls.
    func translateBatch(
        texts: [String],
        from sourceLanguage: String,
        to targetLanguage: String
    ) async throws -> [String] {

        var entries: [BatchEntry] = []
        for (index, text) in texts.enumerated() {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                entries.append(BatchEntry(index: index, text: trimmed))
            }
        }
        guard !entries.isEmpty else { return Array(repeating: "", count: texts.count) }

        let sourceTag = Self.languageTag(sourceLanguage)
        let targetTag = Self.languageTag(targetLanguage)
        let pairKey = "\(sourceTag)|\(targetTag)"

        let source = Locale.Language(identifier: sourceTag)
        let target = Locale.Language(identifier: targetTag)

        let requests: [TranslationSession.Request] = entries.map { entry in
            TranslationSession.Request(
                sourceText: entry.text,
                clientIdentifier: String(entry.index)
            )
        }

        let started = Date()
        do {
            try Task.checkCancellation()
            let session = self.session(for: pairKey, source: source, target: target)
            let responses: [TranslationSession.Response] = try await Self.withTimeout(
                seconds: Self.batchTimeout,
                phase: "batch translate"
            ) {
                try await session.translations(from: requests)
            }
            try Task.checkCancellation()
            let results = Self.mapBatchResponses(responses, count: texts.count)
            warmPairs.insert(pairKey)

            let elapsed = Date().timeIntervalSince(started)
            Self.diagnosticLogger.info("provider=Apple onDevice batch count=\(entries.count, privacy: .public) source=\(sourceTag, privacy: .public) target=\(targetTag, privacy: .public) seconds=\(elapsed, privacy: .public)")
            return results
        } catch {
            discardSession(for: pairKey)
            Self.logFailure(error, phase: "batch translate", count: entries.count, source: sourceTag, target: targetTag)
            if error is CancellationError { throw error }

            // One clean retry: translationd occasionally wedges on the first
            // batched call after a language switch.
            do {
                try Task.checkCancellation()
                let session = self.session(for: pairKey, source: source, target: target)
                let responses: [TranslationSession.Response] = try await Self.withTimeout(
                    seconds: Self.batchTimeout,
                    phase: "batch translate retry"
                ) {
                    try await session.translations(from: requests)
                }
                try Task.checkCancellation()
                let results = Self.mapBatchResponses(responses, count: texts.count)
                warmPairs.insert(pairKey)
                return results
            } catch {
                discardSession(for: pairKey)
                Self.logFailure(error, phase: "batch translate retry", count: entries.count, source: sourceTag, target: targetTag)
                throw Self.mapError(error)
            }
        }
    }

    /// One text chunk, with a fresh session and one retry on failure.
    private func translateOnce(
        _ text: String,
        pairKey: String,
        source: Locale.Language,
        target: Locale.Language,
        sourceTag: String,
        targetTag: String,
        phase: String
    ) async throws -> String {
        let timeout = warmPairs.contains(pairKey) ? Self.requestTimeout : Self.coldStartTimeout

        do {
            let session = self.session(for: pairKey, source: source, target: target)
            let response = try await Self.withTimeout(seconds: timeout, phase: phase) {
                try await session.translate(text)
            }
            try Task.checkCancellation()
            let translated = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !translated.isEmpty else { throw TranslationServiceError.emptyResult }
            warmPairs.insert(pairKey)
            return translated
        } catch {
            discardSession(for: pairKey)
            Self.logFailure(error, phase: phase, source: sourceTag, target: targetTag)
            if error is CancellationError { throw error }

            do {
                try Task.checkCancellation()
                let session = self.session(for: pairKey, source: source, target: target)
                let response = try await Self.withTimeout(seconds: Self.coldStartTimeout, phase: "\(phase) retry") {
                    try await session.translate(text)
                }
                try Task.checkCancellation()
                let translated = response.targetText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !translated.isEmpty else { throw TranslationServiceError.emptyResult }
                warmPairs.insert(pairKey)
                return translated
            } catch {
                discardSession(for: pairKey)
                Self.logFailure(error, phase: "\(phase) retry", source: sourceTag, target: targetTag)
                throw Self.mapError(error)
            }
        }
    }

    private func session(
        for pairKey: String,
        source: Locale.Language,
        target: Locale.Language
    ) -> TranslationSession {
        if let cached = sessions[pairKey] {
            return cached
        }
        let session = TranslationSession(installedSource: source, target: target)
        sessions[pairKey] = session
        warmPairs.remove(pairKey)
        return session
    }

    private func discardSession(for pairKey: String) {
        let session = sessions.removeValue(forKey: pairKey)
        warmPairs.remove(pairKey)
        if #available(macOS 26.0, *) {
            session?.cancel()
        }
    }

    private static func mapBatchResponses(
        _ responses: [TranslationSession.Response],
        count: Int
    ) -> [String] {
        var results = Array(repeating: "", count: count)
        for response in responses {
            guard let identifier = response.clientIdentifier,
                  let index = Int(identifier),
                  results.indices.contains(index) else { continue }
            results[index] = response.targetText
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return results
    }

    private static func mapError(_ error: Error) -> Error {
        if let translationError = error as? TranslationServiceError {
            return translationError
        }
        return TranslationServiceError.underlying(error)
    }

    private static func logFailure(
        _ error: Error,
        phase: String,
        count: Int? = nil,
        source: String,
        target: String
    ) {
        let countText = count.map { " count=\($0)" } ?? ""
        diagnosticLogger.error("provider=Apple onDevice failed phase=\(phase, privacy: .public)\(countText, privacy: .public) source=\(source, privacy: .public) target=\(target, privacy: .public) error=\(String(reflecting: error), privacy: .public)")
    }

    /// Splits long text at sentence or whitespace boundaries and keeps the exact
    /// separator that followed each split, so the translated chunks can be joined
    /// without losing the original line structure.
    private struct Chunk {
        let text: String
        let separator: String
    }

    private static func chunks(of text: String, maxLength: Int = maxChunkLength) -> [Chunk] {
        let characters = Array(text)
        guard characters.count > maxLength else {
            return [Chunk(text: String(characters), separator: "")]
        }

        var result: [Chunk] = []
        var start = 0

        while start < characters.count {
            if characters.count - start <= maxLength {
                result.append(Chunk(text: String(characters[start...]), separator: ""))
                break
            }

            let windowEnd = start + maxLength - 1
            var splitAt = -1
            for index in stride(from: windowEnd, through: start + 1, by: -1)
            where isSentenceBoundary(characters[index]) {
                splitAt = index
                break
            }
            if splitAt < 0 {
                for index in stride(from: windowEnd, through: start + 1, by: -1)
                where characters[index].isWhitespace {
                    splitAt = index
                    break
                }
            }
            if splitAt < 0 {
                splitAt = windowEnd
            }

            let chunkText = String(characters[start...splitAt])
            var next = splitAt + 1
            while next < characters.count && characters[next].isWhitespace {
                next += 1
            }
            let separator = String(characters[(splitAt + 1)..<next])
            result.append(Chunk(text: chunkText, separator: separator))
            start = next
        }

        return result
    }

    private static func isSentenceBoundary(_ character: Character) -> Bool {
        switch character {
        case ".", "!", "?", ";", "。", "！", "？", "；", "\n":
            return true
        default:
            return false
        }
    }

    /// HT uses short codes ("zh", "en", "fi", "ru", "sv"); the Translation framework
    /// needs concrete BCP-47 tags. zh-Hans is the Simplified Chinese model tag.
    private static func languageTag(_ code: String) -> String {
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = normalized.split(separator: "-").first.map(String.init) ?? normalized

        switch base {
        case "zh":
            return "zh-Hans"
        case "en":
            return "en-US"
        case "fi":
            return "fi-FI"
        case "ru":
            return "ru-RU"
        case "sv":
            return "sv-SE"
        default:
            return normalized.isEmpty ? base : normalized
        }
    }

    /// Guarantees HT can never hang forever if the system translation daemon
    /// becomes wedged again (it happened once on 20 Nov 2026).
    private static func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        phase: String,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let once = Once<T>(continuation)
            Task {
                do {
                    once.resume(with: .success(try await operation()))
                } catch {
                    once.resume(with: .failure(error))
                }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                once.resume(with: .failure(TranslationServiceError.timedOut(phase)))
            }
        }
    }
}

private struct BatchEntry {
    let index: Int
    let text: String
}

/// Resolves a continuation exactly once, even if the operation finishes at the
/// same moment the timeout fires.
private final class Once<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var isDone = false
    private let continuation: CheckedContinuation<T, Error>

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    func resume(with result: Result<T, Error>) {
        lock.lock()
        if isDone {
            lock.unlock()
            return
        }
        isDone = true
        lock.unlock()

        switch result {
        case .success(let value):
            continuation.resume(returning: value)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }
}

private enum TranslationServiceError: LocalizedError {
    case timedOut(String)
    case emptyResult
    case underlying(Error)

    var errorDescription: String? {
        switch self {
        case .timedOut(let phase):
            return "On-device translation timed out during \(phase). Restart the system translation service and try again."
        case .emptyResult:
            return "On-device translation returned an empty result."
        case .underlying(let error):
            return "On-device translation failed: \(error.localizedDescription)"
        }
    }
}
