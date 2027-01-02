import Foundation
import CryptoKit
import Security

/// One-time, manual OpenRouter translation for Area B. This is the only
/// cloud translation path in HT and it is deliberately opt-in per press:
/// nothing calls it automatically, there are no retries, and results are
/// cached by text hash so re-pressing on unchanged text costs no quota.
/// The API key lives only in the macOS Keychain (service
/// "com.mikko.HT.openrouter", account "openrouter") — never in
/// UserDefaults, files, or source.
final class OpenRouterTranslationService {

    static let shared = OpenRouterTranslationService()

    private static let keychainService = "com.mikko.HT.openrouter"
    private static let keychainAccount = "openrouter"
    private static let modelDefaultsKey = "openRouterModel"
    private static let cacheDefaultsKey = "OpenRouterTranslationCache.v1"
    private static let dailyDateDefaultsKey = "openRouterDailyDate"
    private static let dailyCountDefaultsKey = "openRouterDailyCount"
    private static let tokenDateDefaultsKey = "openRouterTokenDate"
    private static let tokenCountDefaultsKey = "openRouterTokenCount"
    // Server-side free-model quota (GET /api/v1/key or a 429's X-RateLimit
    // headers). The OpenRouter counter runs on the UTC day, not local time.
    private static let quotaDayDefaultsKey = "openRouterQuotaUTCDay"
    private static let quotaUsedDefaultsKey = "openRouterQuotaUsed"
    private static let quotaLimitDefaultsKey = "openRouterQuotaLimit"
    private static let quotaRemainingDefaultsKey = "openRouterQuotaRemaining"
    private static let quotaResetEpochDefaultsKey = "openRouterQuotaResetEpoch"

    var model: String {
        let stored = UserDefaults.standard.string(forKey: Self.modelDefaultsKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (stored?.isEmpty == false) ? stored! : "openrouter/free"
    }

    var todaysRequestCount: Int {
        let today = Self.dayString()
        guard UserDefaults.standard.string(forKey: Self.dailyDateDefaultsKey) == today else { return 0 }
        return UserDefaults.standard.integer(forKey: Self.dailyCountDefaultsKey)
    }

    /// Prompt + completion tokens HT has sent/received today (local day).
    /// Free models cost $0, so this is informational only.
    var todaysTokenCount: Int {
        let today = Self.dayString()
        guard UserDefaults.standard.string(forKey: Self.tokenDateDefaultsKey) == today else { return 0 }
        return UserDefaults.standard.integer(forKey: Self.tokenCountDefaultsKey)
    }

    /// Last known server-side free-model quota, e.g.
    /// "free-model quota 45/50 left, resets 02:00 local".
    /// nil until the first fetch/429 (or after the UTC day rolls over).
    var quotaSummary: String? {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: Self.quotaDayDefaultsKey) == Self.utcDayString() else { return nil }
        let limit = defaults.integer(forKey: Self.quotaLimitDefaultsKey)
        guard limit > 0 else { return nil }
        let used = defaults.integer(forKey: Self.quotaUsedDefaultsKey)
        let remaining = defaults.integer(forKey: Self.quotaRemainingDefaultsKey)
        return "free-model quota \(remaining)/\(limit) left (used \(used)), resets \(Self.resetTimeString()) local"
    }

    /// Reads GET /api/v1/key for the free-model daily counter. Key-info
    /// reads are explicitly free — they never count toward the limit —
    /// so this can run after every manual AI press without spending quota.
    /// Returns the refreshed summary, or the previous one on failure.
    func refreshQuotaSummary() async -> String? {
        guard let apiKey = Self.keychainAPIKey() else { return quotaSummary }
        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/key")!)
        request.timeoutInterval = 15
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("Hjärna Talk", forHTTPHeaderField: "X-OpenRouter-Title")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = object["data"] as? [String: Any],
              let free = payload["free_model_daily_requests"] as? [String: Any],
              let limit = free["limit"] as? Int, limit > 0 else {
            return quotaSummary
        }
        let used = free["used"] as? Int ?? 0
        let remaining = free["remaining"] as? Int ?? max(0, limit - used)

        let defaults = UserDefaults.standard
        defaults.set(Self.utcDayString(), forKey: Self.quotaDayDefaultsKey)
        defaults.set(used, forKey: Self.quotaUsedDefaultsKey)
        defaults.set(limit, forKey: Self.quotaLimitDefaultsKey)
        defaults.set(remaining, forKey: Self.quotaRemainingDefaultsKey)
        // The daily counter resets at 00:00 UTC; no header gives an exact
        // instant here, so clear any stale one and fall back to UTC midnight.
        defaults.set(0, forKey: Self.quotaResetEpochDefaultsKey)
        return quotaSummary
    }

    /// Captures X-RateLimit-* from a free-model 429 so the tooltip/error
    /// can show the true remaining count and exact reset instant.
    private static func recordFreeDailyRateLimit(from http: HTTPURLResponse, message: String) {
        guard message.contains("free-models-per-day") else { return }
        let defaults = UserDefaults.standard
        let limit = http.value(forHTTPHeaderField: "X-RateLimit-Limit").flatMap(Int.init)
            ?? defaults.integer(forKey: quotaLimitDefaultsKey)
        let remaining = http.value(forHTTPHeaderField: "X-RateLimit-Remaining").flatMap(Int.init)
        let resetMs = http.value(forHTTPHeaderField: "X-RateLimit-Reset").flatMap(Double.init)

        defaults.set(utcDayString(), forKey: quotaDayDefaultsKey)
        if limit > 0 { defaults.set(limit, forKey: quotaLimitDefaultsKey) }
        if let remaining {
            defaults.set(remaining, forKey: quotaRemainingDefaultsKey)
            if limit > 0 { defaults.set(max(0, limit - remaining), forKey: quotaUsedDefaultsKey) }
        }
        if let resetMs, resetMs > 0 {
            defaults.set(resetMs / 1000, forKey: quotaResetEpochDefaultsKey)
        }
    }

    func translateOnce(text: String, from sourceLanguage: String, to targetLanguage: String) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let cacheKey = Self.cacheKey(text: trimmed, from: sourceLanguage, to: targetLanguage, model: model)
        if let cached = Self.cachedTranslation(for: cacheKey) {
            return cached
        }

        guard let apiKey = Self.keychainAPIKey() else {
            throw OpenRouterTranslationError.missingKey
        }

        Self.recordDailyRequest()

        var request = URLRequest(url: URL(string: "https://openrouter.ai/api/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("Hjärna Talk", forHTTPHeaderField: "X-OpenRouter-Title")

        let systemPrompt = """
        You are a translation engine for a language-learning app. Translate the user's text from \(Self.languageName(sourceLanguage)) to \(Self.languageName(targetLanguage)). Return ONLY the translation — no explanation, quotes, or commentary. Preserve line breaks, numbers, and tone. Keep it natural and faithful.
        """
        let body: [String: Any] = [
            "model": model,
            "temperature": 0,
            "stream": false,
            // Reasoning models spend part of the completion budget on
            // internal reasoning before answering; a text-scaled cap
            // (256 for a short sentence) gets exhausted with
            // finish_reason=length and no content. Actual usage is
            // metered per token, so a generous ceiling costs nothing
            // when the answer is short.
            "max_tokens": 8192,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": trimmed]
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw OpenRouterTranslationError.badResponse
        }
        guard (200...299).contains(http.statusCode) else {
            let snippet = Self.errorSnippet(from: data)
            if http.statusCode == 429 {
                Self.recordFreeDailyRateLimit(from: http, message: snippet)
            }
            throw OpenRouterTranslationError.httpStatus(http.statusCode, snippet)
        }

        // Metered per token (free models cost $0, but the counter is nice
        // to see). Recorded before extraction so partial/odd payloads still
        // count what the provider actually billed.
        Self.recordDailyUsage(from: data)

        let result: String
        if let extracted = Self.extractCompletionText(from: data) {
            result = extracted
        } else {
            // Surface whatever the provider actually returned (often an
            // error-shaped body) instead of a generic decoding failure.
            throw OpenRouterTranslationError.unreadableResponse(Self.errorSnippet(from: data, limit: 500))
        }
        let cleanedResult = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedResult.isEmpty else {
            throw OpenRouterTranslationError.emptyResponse
        }

        Self.storeCachedTranslation(cleanedResult, for: cacheKey)
        return cleanedResult
    }

    // MARK: - Cache and daily counter

    private static func cacheKey(text: String, from: String, to: String, model: String) -> String {
        let raw = "\(model)|\(from)|\(to)|\(text)"
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private static func cachedTranslation(for key: String) -> String? {
        let cache = UserDefaults.standard.dictionary(forKey: cacheDefaultsKey) as? [String: String]
        return cache?[key]
    }

    private static func storeCachedTranslation(_ value: String, for key: String) {
        var cache = UserDefaults.standard.dictionary(forKey: cacheDefaultsKey) as? [String: String] ?? [:]
        if cache.count >= 1000 {
            cache.removeAll()
        }
        cache[key] = value
        UserDefaults.standard.set(cache, forKey: cacheDefaultsKey)
    }

    private static func dayString() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: Date())
    }

    private static func recordDailyRequest() {
        let today = dayString()
        if UserDefaults.standard.string(forKey: dailyDateDefaultsKey) == today {
            UserDefaults.standard.set(UserDefaults.standard.integer(forKey: dailyCountDefaultsKey) + 1, forKey: dailyCountDefaultsKey)
        } else {
            UserDefaults.standard.set(today, forKey: dailyDateDefaultsKey)
            UserDefaults.standard.set(1, forKey: dailyCountDefaultsKey)
        }
    }

    private static func recordDailyTokens(_ count: Int) {
        guard count > 0 else { return }
        let today = dayString()
        if UserDefaults.standard.string(forKey: tokenDateDefaultsKey) == today {
            UserDefaults.standard.set(UserDefaults.standard.integer(forKey: tokenCountDefaultsKey) + count, forKey: tokenCountDefaultsKey)
        } else {
            UserDefaults.standard.set(today, forKey: tokenDateDefaultsKey)
            UserDefaults.standard.set(count, forKey: tokenCountDefaultsKey)
        }
    }

    /// Sums `usage.prompt_tokens + usage.completion_tokens` from a
    /// chat-completion payload. Tolerates missing fields; ignores payloads
    /// without a usage block (some free providers omit it).
    private static func recordDailyUsage(from data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let usage = object["usage"] as? [String: Any] else { return }
        let prompt = usage["prompt_tokens"] as? Int ?? 0
        let completion = usage["completion_tokens"] as? Int ?? 0
        let total = (prompt + completion) > 0 ? (prompt + completion) : (usage["total_tokens"] as? Int ?? 0)
        recordDailyTokens(total)
    }

    // MARK: - Quota timing (OpenRouter's free-model counter is UTC-day based)

    private static func utcDayString() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: Date())
    }

    /// Exact reset instant from a 429's X-RateLimit-Reset when known,
    /// otherwise the next 00:00 UTC (the documented daily roll-over).
    private static func resetDate() -> Date {
        let epoch = UserDefaults.standard.double(forKey: quotaResetEpochDefaultsKey)
        if epoch > 0 {
            let headerDate = Date(timeIntervalSince1970: epoch)
            if headerDate > Date() { return headerDate }
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let startOfDay = calendar.startOfDay(for: Date())
        return calendar.date(byAdding: .day, value: 1, to: startOfDay)
            ?? startOfDay.addingTimeInterval(86_400)
    }

    /// Internal (not private) so `OpenRouterTranslationError` can append
    /// the reset time to 429 messages.
    static func resetTimeString() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter.string(from: resetDate())
    }

    // MARK: - Keychain

    /// Saves the key as an item created by HT itself. App-created items are
    /// trusted by their creator, so later reads by HT do not prompt for the
    /// login keychain password the way a Terminal-created item does.
    func saveAPIKey(_ rawKey: String) -> OSStatus {
        let cleaned = Self.cleanedKey(rawKey)
        guard !cleaned.isEmpty else { return errSecParam }

        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount
        ]
        SecItemDelete(baseQuery as CFDictionary)

        var attributes = baseQuery
        attributes[kSecValueData as String] = Data(cleaned.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil)
    }

    private static func cleanedKey(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("Bearer ") {
            cleaned = String(cleaned.dropFirst("Bearer ".count))
        }
        return cleaned.components(separatedBy: .whitespacesAndNewlines).joined()
    }

    private static func keychainAPIKey() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let key = String(data: data, encoding: .utf8) else {
            return nil
        }
        let cleaned = cleanedKey(key)
        return cleaned.isEmpty ? nil : cleaned
    }

    // MARK: - Helpers

    private static func languageName(_ code: String) -> String {
        switch String(code.lowercased().prefix(2)) {
        case "zh": return "Chinese"
        case "fi": return "Finnish"
        case "ru": return "Russian"
        case "sv": return "Swedish"
        case "en": return "English"
        default: return code
        }
    }

    private static func errorSnippet(from data: Data, limit: Int = 200) -> String {
        if let decoded = try? JSONDecoder().decode(ErrorResponse.self, from: data),
           let message = decoded.error?.message, !message.isEmpty {
            return message
        }
        let text = String(data: data, encoding: .utf8) ?? ""
        return String(text.prefix(limit))
    }

    /// Tolerant text extraction for chat-completion shapes that strict
    /// Decodable structs reject (null content, reasoning parts, delta
    /// carriers, Responses-style output). Returns nil only when no usable
    /// text exists anywhere in the payload.
    private static func extractCompletionText(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        func textFrom(_ carrier: Any?) -> String? {
            guard let message = carrier as? [String: Any] else { return nil }
            if let string = message["content"] as? String, !string.isEmpty {
                return string
            }
            if let parts = message["content"] as? [[String: Any]] {
                let joined = parts.compactMap { $0["text"] as? String }.joined()
                if !joined.isEmpty { return joined }
            }
            return nil
        }

        if let choices = object["choices"] as? [[String: Any]], let first = choices.first {
            if let text = textFrom(first["message"]) ?? textFrom(first["delta"]) {
                return text
            }
        }

        if let string = object["output_text"] as? String, !string.isEmpty {
            return string
        }

        if let output = object["output"] as? [[String: Any]] {
            let joined = output
                .flatMap { $0["content"] as? [[String: Any]] ?? [] }
                .compactMap { $0["text"] as? String }
                .joined()
            if !joined.isEmpty { return joined }
        }

        return nil
    }

    private struct ErrorResponse: Decodable {
        struct Detail: Decodable {
            let message: String?
        }
        let error: Detail?
    }
}

private enum Content: Decodable {
    case string(String)
    case parts([Part])

    struct Part: Decodable {
        let text: String?
    }

    var text: String {
        switch self {
        case .string(let value): return value
        case .parts(let parts): return parts.compactMap(\.text).joined()
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(String.self) {
            self = .string(value)
        } else {
            self = .parts(try container.decode([Part].self))
        }
    }
}

enum OpenRouterTranslationError: LocalizedError {
    case missingKey
    case badResponse
    case emptyResponse
    case unreadableResponse(String)
    case httpStatus(Int, String)

    var errorDescription: String? {
        switch self {
        case .missingKey:
            return "No OpenRouter API key in the keychain. Create a free key at openrouter.ai, then run in Terminal: security add-generic-password -a openrouter -s com.mikko.HT.openrouter -w"
        case .badResponse:
            return "OpenRouter returned an unreadable response."
        case .emptyResponse:
            return "OpenRouter returned an empty translation."
        case .unreadableResponse(let snippet):
            return "OpenRouter returned an unreadable response\(snippet.isEmpty ? "" : ": \(snippet)")"
        case .httpStatus(let code, let snippet):
            let base = "OpenRouter HTTP \(code)\(snippet.isEmpty ? "" : ": \(snippet)")"
            if code == 401 {
                return base + " — the Keychain item may hold the wrong value. Re-add the OpenRouter key (sk-or-v1-…) with: security add-generic-password -U -a openrouter -s com.mikko.HT.openrouter -w"
            }
            if code == 429, snippet.contains("free-models-per-day") {
                return base + " — free-model quota resets at \(OpenRouterTranslationService.resetTimeString()) local"
            }
            return base
        }
    }
}
