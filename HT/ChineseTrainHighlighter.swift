import SwiftUI
import AppKit

/// Marks the words in a train card's translation that correspond to the
/// characters shared with the neighbouring cards.
///
/// The character sense comes from the same local CC-CEDICT/HSK data the train
/// already uses. When the stored translation is not in English, the sense is
/// translated with the free on-device Apple translator and matched against the
/// actual translation text. Nothing is highlighted unless a confident word
/// match is present, so a missing highlight simply means the translation does
/// not spell that character's meaning out.
@MainActor
enum ChineseTrainHighlighter {

    static func build(
        links: [ChineseTrainLink],
        translationLanguages: [String],
        translations: [String: [String: String]]
    ) async -> [String: AttributedString] {
        guard !links.isEmpty else { return [:] }

        let bridges = await bridgeInfo(for: links)
        let linesByIndex = displayedLines(
            links: links,
            translationLanguages: translationLanguages,
            translations: translations
        )

        // Collect the source strings that need target-language keywords.
        var glossesByLanguage: [String: Set<String>] = [:]
        var charactersByLanguage: [String: Set<String>] = [:]

        for index in links.indices {
            let entries = bridges[index] ?? []
            for line in linesByIndex[index] ?? [] where line.language != "zh" {
                for entry in entries {
                    charactersByLanguage[line.language, default: []]
                        .insert(String(entry.character))
                    if line.language != "en" {
                        glossesByLanguage[line.language, default: []]
                            .insert(entry.gloss)
                    }
                }
            }
        }

        var keywordsByLanguage: [String: [String: [String]]] = [:]
        let languages = Set(glossesByLanguage.keys)
            .union(Set(charactersByLanguage.keys))

        for language in languages {
            var keywords: [String: [String]] = [:]

            if language != "en" {
                let glosses = Array(glossesByLanguage[language] ?? [])
                let translated = await TranslationKeywords.keywords(
                    for: glosses,
                    from: "en",
                    to: language
                )
                keywords.merge(translated, uniquingKeysWith: { $1 })
            }

            let characters = Array(charactersByLanguage[language] ?? [])
            let translated = await TranslationKeywords.keywords(
                for: characters,
                from: "zh",
                to: language
            )
            keywords.merge(translated, uniquingKeysWith: { $1 })

            keywordsByLanguage[language] = keywords
        }

        var result: [String: AttributedString] = [:]

        for index in links.indices {
            let link = links[index]
            let entries = bridges[index] ?? []

            for line in linesByIndex[index] ?? [] {
                var keywords: [String] = []

                if line.language == "en" {
                    for entry in entries {
                        keywords += KeywordRules.fromEnglishGloss(entry.gloss)
                        keywords += keywordsByLanguage["en"]?[String(entry.character)] ?? []
                    }
                } else if line.language != "zh" {
                    for entry in entries {
                        keywords += keywordsByLanguage[line.language]?[entry.gloss] ?? []
                        keywords += keywordsByLanguage[line.language]?[String(entry.character)] ?? []
                    }
                }

                let unique = KeywordRules.unique(keywords)
                let ranges = KeywordRules.ranges(
                    in: line.text,
                    keywords: unique,
                    language: line.language
                )
                let base: Color = line.isPrimary
                    ? .secondary
                    : Color(nsColor: .tertiaryLabelColor)
                result["\(link.word)|\(line.key)"] = attributed(
                    line.text,
                    ranges: ranges,
                    base: base
                )
            }
        }

        return result
    }

    // MARK: - Bridge meanings

    private struct BridgeMeaning {
        let character: Character
        let gloss: String
    }

    private static func bridgeInfo(
        for links: [ChineseTrainLink]
    ) async -> [Int: [BridgeMeaning]] {
        var result: [Int: [BridgeMeaning]] = [:]

        for index in links.indices {
            var meanings: [BridgeMeaning] = []
            var seen: Set<String> = []

            // Incoming bridge: the character handed over by the previous card.
            // Its sense is resolved in this card's own reading.
            if let character = links[index].bridge?.first {
                let gloss = await glossInContext(character, link: links[index])
                    ?? links[index].bridgeGloss
                    ?? ""
                if !gloss.isEmpty, seen.insert(gloss).inserted {
                    meanings.append(BridgeMeaning(character: character, gloss: gloss))
                }
            }

            // Outgoing bridge: already glossed in this card's context by the
            // train service, so 更 keeps the sense it has in this word.
            if index + 1 < links.count,
               let character = links[index + 1].bridge?.first,
               let gloss = links[index + 1].bridgeGloss,
               !gloss.isEmpty,
               seen.insert(gloss).inserted {
                meanings.append(BridgeMeaning(character: character, gloss: gloss))
            }

            result[index] = meanings
        }

        return result
    }

    private static func glossInContext(
        _ character: Character,
        link: ChineseTrainLink
    ) async -> String? {
        guard let stringIndex = link.word.firstIndex(of: character) else { return nil }
        let position = link.word.distance(from: link.word.startIndex, to: stringIndex)
        let reading = ChineseTrainText.syllable(
            in: link.word,
            pinyin: link.pinyin,
            at: position
        )
        return await ChineseDriftService.shared.characterGloss(
            for: character,
            pinyin: reading
        )
    }

    // MARK: - Displayed lines

    private struct DisplayLine {
        let key: String
        let text: String
        let language: String
        let isPrimary: Bool
    }

    private static func displayedLines(
        links: [ChineseTrainLink],
        translationLanguages: [String],
        translations: [String: [String: String]]
    ) -> [Int: [DisplayLine]] {
        var result: [Int: [DisplayLine]] = [:]

        for (index, link) in links.enumerated() {
            let gloss = link.gloss.trimmingCharacters(in: .whitespacesAndNewlines)
            var lines: [DisplayLine] = []

            if !gloss.isEmpty {
                lines.append(
                    DisplayLine(
                        key: "primary",
                        text: gloss,
                        language: normalizedLanguage(
                            link.source == .vault ? link.translationLanguage : "en"
                        ),
                        isPrimary: true
                    )
                )
            }

            for language in translationLanguages {
                guard let raw = translations[link.word]?[language] else { continue }
                let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, text != gloss else { continue }
                lines.append(
                    DisplayLine(
                        key: language,
                        text: text,
                        language: normalizedLanguage(language),
                        isPrimary: false
                    )
                )
            }

            result[index] = lines
        }

        return result
    }

    private static func normalizedLanguage(_ code: String?) -> String {
        let prefix = String((code ?? "").lowercased().prefix(2))
        return prefix.isEmpty ? "en" : prefix
    }

    // MARK: - Attributed string

    private static func attributed(
        _ text: String,
        ranges: [Range<String.Index>],
        base: Color
    ) -> AttributedString {
        guard !ranges.isEmpty else {
            var plain = AttributedString(text)
            plain.foregroundColor = base
            return plain
        }

        var result = AttributedString()
        var cursor = text.startIndex

        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            guard range.lowerBound >= cursor else { continue }

            if cursor < range.lowerBound {
                var part = AttributedString(String(text[cursor..<range.lowerBound]))
                part.foregroundColor = base
                result += part
            }

            var part = AttributedString(String(text[range]))
            part.foregroundColor = Color.accentColor
            part.backgroundColor = Color.accentColor.opacity(0.14)
            result += part
            cursor = range.upperBound
        }

        if cursor < text.endIndex {
            var part = AttributedString(String(text[cursor...]))
            part.foregroundColor = base
            result += part
        }

        return result
    }
}

// MARK: - Keyword translation

/// Small persistent cache around the on-device translator. Glosses repeat
/// across chains, so the second train does not pay for the same lookup again.
@MainActor
private enum TranslationKeywords {

    static func keywords(
        for texts: [String],
        from source: String,
        to target: String
    ) async -> [String: [String]] {
        guard !texts.isEmpty else { return [:] }

        var result: [String: [String]] = [:]
        var missing: [String] = []

        for text in texts {
            if let cached = PhraseStore.shared.explorerPlaybackTranslation(
                for: text,
                sourceLanguage: source,
                targetLanguage: target
            ) {
                result[text] = KeywordRules.words(in: cached)
            } else {
                missing.append(text)
            }
        }

        let unique = Array(Set(missing))
        guard !unique.isEmpty else { return result }

        guard let translated = try? await TranslatorService.shared.translateBatch(
            texts: unique,
            from: source,
            to: target
        ) else {
            return result
        }

        for (text, value) in zip(unique, translated) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            PhraseStore.shared.saveExplorerPlaybackTranslation(
                trimmed,
                for: text,
                sourceLanguage: source,
                targetLanguage: target
            )
            result[text] = KeywordRules.words(in: trimmed)
        }

        return result
    }
}

// MARK: - Matching

private enum KeywordRules {

    /// Gloss words that carry no meaning worth matching on their own. Content
    /// words such as 多 "many; much" or 说 "to speak" survive this list.
    private static let stopwords: Set<String> = [
        "a", "an", "the", "to", "of", "in", "on", "at", "for", "with", "and",
        "or", "but", "is", "are", "be", "been", "being", "was", "were", "this",
        "that", "these", "those", "it", "its", "as", "by", "from", "into",
        "onto", "over", "under", "up", "down", "out", "off", "about", "after",
        "before", "during", "through", "between", "within", "without", "also",
        "just", "very", "so", "such", "not", "no", "nor", "only", "even", "ever",
        "still", "yet", "again", "once", "how", "what", "when", "where", "who",
        "why", "which", "can", "may", "might", "must", "shall", "should",
        "would", "could", "will", "one", "ones"
    ]

    static func unique(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Pulls the meaningful words out of an English CC-CEDICT/HSK sense.
    static func fromEnglishGloss(_ gloss: String) -> [String] {
        let cleaned = gloss
            .replacingOccurrences(of: "…", with: " ")
            .replacingOccurrences(of: "(", with: " ")
            .replacingOccurrences(of: ")", with: " ")
            .replacingOccurrences(of: "[", with: " ")
            .replacingOccurrences(of: "]", with: " ")

        let senses = cleaned.split {
            $0 == ";" || $0 == "," || $0 == "/" || $0 == "|"
        }

        var result: [String] = []
        for sense in senses {
            for token in sense.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                let word = normalize(String(token))
                guard word.count >= 3, !stopwords.contains(word) else { continue }
                result.append(word)
            }
        }
        return unique(result)
    }

    /// Splits a translated gloss such as "говорить, сказать" into matchable
    /// words. Hyphens split too, so "по-китайски" yields "китайски".
    static func words(in text: String) -> [String] {
        text.split {
            !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "’"
        }
        .map { normalize(String($0)) }
        .filter { !$0.isEmpty }
    }

    static func ranges(
        in text: String,
        keywords: [String],
        language: String
    ) -> [Range<String.Index>] {
        guard !keywords.isEmpty, !text.isEmpty else { return [] }

        let words = unique(keywords.map(normalize).filter { !$0.isEmpty })
        guard !words.isEmpty else { return [] }

        let english = language == "en"
        var result: [Range<String.Index>] = []
        var start: String.Index?

        func check(_ range: Range<String.Index>) {
            let word = normalize(String(text[range]))
            guard !word.isEmpty else { return }
            if matches(word: word, keywords: words, english: english) {
                result.append(range)
            }
        }

        for index in text.indices {
            let character = text[index]
            let isWord = character.isLetter
                || character.isNumber
                || character == "'"
                || character == "’"
            if isWord {
                if start == nil { start = index }
            } else if let wordStart = start {
                check(wordStart..<index)
                start = nil
            }
        }

        if let wordStart = start {
            check(wordStart..<text.endIndex)
        }

        return result
    }

    private static func matches(
        word: String,
        keywords: [String],
        english: Bool
    ) -> Bool {
        for keyword in keywords {
            if word == keyword { return true }

            if english {
                if isEnglishInflection(word, of: keyword) { return true }
            } else if keyword.count >= 5 {
                // Russian/Finnish stems: "говорить" should meet "говорит",
                // while short words such as "день" stay exact to avoid
                // matching "деньги".
                let stemLength = keyword.count >= 6 ? 5 : 4
                let stem = String(keyword.prefix(stemLength))
                guard word.count >= stemLength else { continue }
                if word.hasPrefix(stem) { return true }
                if keyword.hasPrefix(String(word.prefix(stemLength))) { return true }
            }
        }
        return false
    }

    private static func isEnglishInflection(_ word: String, of keyword: String) -> Bool {
        if word == keyword + "s"
            || word == keyword + "es"
            || word == keyword + "ed"
            || word == keyword + "ing"
            || word == keyword + "d" {
            return true
        }

        if keyword.hasSuffix("e") {
            let base = String(keyword.dropLast())
            if word == base + "ing" || word == base + "ed" { return true }
        }

        if keyword.hasSuffix("y") {
            let base = String(keyword.dropLast())
            if word == base + "ies" || word == base + "ied" { return true }
        }

        return false
    }

    private static func normalize(_ text: String) -> String {
        text
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "‘", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
