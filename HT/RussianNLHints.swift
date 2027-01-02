import Foundation
import NaturalLanguage

/// Bridges Apple's NLTagger to the deterministic Russian analyzer.
///
/// The lemma is the valuable part: it powers the `surface == lemma` check that
/// separates a citation form like "дом" from an inflected form like "столом".
/// The lexical class is passed through as a weak fallback only; NLTagger calls
/// "уверенность" and "языком" verbs, so it must not override the suffix rules.
enum RussianNLHints {

    static func hints(for text: String) -> [String: RussianTokenHint] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [:] }

        let range = text.startIndex..<text.endIndex
        let language = NLLanguage(rawValue: "ru")

        var lemmas: [String: String] = [:]
        var classes: [String: RussianWordClass] = [:]

        let lemmaTagger = NLTagger(tagSchemes: [.lemma])
        lemmaTagger.string = text
        lemmaTagger.setLanguage(language, range: range)
        lemmaTagger.enumerateTags(
            in: range,
            unit: .word,
            scheme: .lemma,
            options: [.omitWhitespace, .omitPunctuation]
        ) { tag, tokenRange in
            guard let tag else { return true }
            let key = normalized(String(text[tokenRange]))
            guard !key.isEmpty else { return true }
            let lemma = tag.rawValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !lemma.isEmpty {
                lemmas[key] = lemma
            }
            return true
        }

        let classTagger = NLTagger(tagSchemes: [.lexicalClass])
        classTagger.string = text
        classTagger.setLanguage(language, range: range)
        classTagger.enumerateTags(
            in: range,
            unit: .word,
            scheme: .lexicalClass,
            options: [.omitWhitespace, .omitPunctuation]
        ) { tag, tokenRange in
            guard let wordClass = wordClass(from: tag) else { return true }
            let key = normalized(String(text[tokenRange]))
            guard !key.isEmpty else { return true }
            classes[key] = wordClass
            return true
        }

        let keys = Set(lemmas.keys).union(classes.keys)
        return Dictionary(uniqueKeysWithValues: keys.map { key in
            (key, RussianTokenHint(lemma: lemmas[key], wordClass: classes[key]))
        })
    }

    private static func normalized(_ token: String) -> String {
        token
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private static func wordClass(from tag: NLTag?) -> RussianWordClass? {
        guard let tag else { return nil }
        switch tag {
        case .noun: return .noun
        case .verb: return .verb
        case .adjective: return .adjective
        case .adverb: return .adverb
        case .pronoun: return .pronoun
        case .preposition: return .preposition
        case .conjunction: return .conjunction
        case .particle: return .particle
        case .number: return .numeral
        default: return nil
        }
    }
}
