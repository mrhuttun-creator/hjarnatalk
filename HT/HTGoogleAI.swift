import AppKit

/// Shared builder for the Google AI ("udm=50") lookups used by HT's
/// explanation buttons. Keeping the prompt construction in one place means
/// Area A, Area C, and the Hanzi Explorer ask the same kind of question.
enum HTGoogleAI {

    /// Human-readable name for HT's short language codes.
    static func languageName(for code: String) -> String {
        switch code.lowercased().prefix(2) {
        case "fi": return "Finnish"
        case "ru": return "Russian"
        case "sv": return "Swedish"
        case "zh": return "Chinese"
        default: return "English"
        }
    }

    static func open(prompt: String) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        var components = URLComponents(string: "https://www.google.com/search")
        components?.queryItems = [
            URLQueryItem(name: "udm", value: "50"),
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "hl", value: "en")
        ]
        guard let url = components?.url else { return }
        NSWorkspace.shared.open(url)
    }

    /// Plain Google web search (no AI-mode `udm=50`). Used by the Area C
    /// structure-component right-click menu, e.g. "<char> chinese
    /// character meaning".
    static func openGoogleSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        var components = URLComponents(string: "https://www.google.com/search")
        components?.queryItems = [
            URLQueryItem(name: "q", value: trimmed)
        ]
        guard let url = components?.url else { return }
        NSWorkspace.shared.open(url)
    }

    /// YouTube's own results page for the same prompt. Same zero-key
    /// pattern as the Google lookups: HT only builds the URL and the
    /// default browser does the rest. Native-language videos surface
    /// naturally because the query itself is in the source language
    /// (no API key, no quota, no requests from HT).
    static func openYouTube(prompt: String) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        var components = URLComponents(string: "https://www.youtube.com/results")
        components?.queryItems = [
            URLQueryItem(name: "search_query", value: trimmed)
        ]
        guard let url = components?.url else { return }
        NSWorkspace.shared.open(url)
    }

    /// A word picked out of the Area C breakdown or the Hanzi Explorer.
    /// The surrounding sentence is included when available so Google can
    /// explain how the word is used, not just what it means.
    static func explainChineseWord(
        _ word: String,
        pinyin: String?,
        context: String?,
        targetLanguageCode: String
    ) -> String {
        let trimmedWord = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWord.isEmpty else { return "" }

        let language = languageName(for: targetLanguageCode)
        var prompt = "Explain the Chinese word \(trimmedWord)"
        if let reading = cleaned(pinyin) {
            prompt += " (pinyin \(reading))"
        }
        if let sentence = cleaned(context), sentence != trimmedWord {
            prompt += " as used in the sentence \"\(clipped(sentence, limit: 240))\""
        }
        prompt += " in \(language). Include a radical breakdown of each character: the radical, the other components, and how they combine into the meaning. Then give the word's pinyin, meaning, and usage examples."
        return prompt
    }

    /// A single character from the Hanzi Explorer's structure section.
    static func explainChineseCharacter(
        _ character: String,
        pinyin: String?,
        targetLanguageCode: String
    ) -> String {
        let language = languageName(for: targetLanguageCode)
        var prompt = "Explain the Chinese character \(character)"
        if let reading = cleaned(pinyin) {
            prompt += " (pinyin \(reading))"
        }
        prompt += " in \(language): meaning, a radical breakdown (the radical, the remaining components, their meanings, and how they combine), structure, pronunciation, and common words that use it."
        return prompt
    }

    static func explainChineseExpression(
        _ expression: String,
        targetLanguageCode: String
    ) -> String {
        let language = languageName(for: targetLanguageCode)
        return "Explain the Chinese expression \(expression) and if it's natural Chinese in \(language), with pinyin and usage examples. Break down each character into its radical and other components, and show how they combine to build the phrase's meaning."
    }

    /// A word picked from the Russian Area C grammar rows. The surrounding
    /// sentence is included so Google can explain the case chain (for example
    /// "уровень владения языком") rather than guessing from the word alone.
    static func explainRussianWord(
        _ word: String,
        lemma: String?,
        caseName: String?,
        context: String?,
        targetLanguageCode: String
    ) -> String {
        let trimmedWord = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedWord.isEmpty else { return "" }

        let answerLanguage = languageName(for: targetLanguageCode)
        let sentence = cleaned(context)
        var prompt: String

        if let sentence, sentence != trimmedWord {
            prompt = "In the Russian sentence \"\(clipped(sentence, limit: 240))\", explain the grammatical case and role of \"\(trimmedWord)\""
        } else {
            prompt = "Explain the grammatical case and role of the Russian word \"\(trimmedWord)\""
        }

        if let lemma = cleaned(lemma), lemma.lowercased() != trimmedWord.lowercased() {
            prompt += " (lemma: \(lemma))"
        }

        if let caseName = cleaned(caseName) {
            prompt += ". Local analysis suggests \(caseName)"
        } else {
            prompt += ". Local analysis could not determine the case"
        }

        prompt += ". Which case is it, what ending marks it, and why? Answer in \(answerLanguage)."
        return prompt
    }

    static func explain(
        _ phrase: String,
        targetLanguageCode: String
    ) -> String {
        let language = languageName(for: targetLanguageCode)
        return "Explain \(phrase) in \(language), with usage examples."
    }

    private static func cleaned(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func clipped(_ value: String, limit: Int) -> String {
        guard value.count > limit else { return value }
        return String(value.prefix(limit - 1)) + "…"
    }

    // MARK: - HanziCraft (public pages, no login/API)

    /// Opens a public HanziCraft page for a selected Chinese string.
    /// Single character -> /character/<encoded>; multi-character word -> /word/<encoded>.
    static func openHanziCraft(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trimmed
        // Single character -> /character/<encoded>; multi-character -> /<encoded> (per user-requested routing).
        let path = trimmed.count == 1 ? "/character/" + encoded : "/" + encoded
        guard let url = URL(string: "https://hanzicraft.com" + path) else { return }
        NSWorkspace.shared.open(url)
    }
}
