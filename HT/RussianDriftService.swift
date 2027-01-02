import Foundation

/// One row in the Russian Word Explorer's bottom section. A row is either a
/// saved phrase that contains a form of the lemma, or a curated root-family
/// word. Clicking it replaces Area A.
struct RussianDriftSuggestion: Identifiable, Sendable {
    let word: String
    let gloss: String?
    let example: String?

    var id: String { "\(word)|\(gloss ?? "")" }
}

struct RussianDriftGroup: Identifiable, Sendable {
    let title: String
    let suggestions: [RussianDriftSuggestion]

    var id: String { title }
}

/// Local-only data for the Russian Word Explorer. There is deliberately no
/// generated etymology and no network fetch here: shared-root words come from
/// a small curated table, and examples come from the user's saved phrases.
@MainActor
final class RussianDriftService {
    static let shared = RussianDriftService()

    private init() {}

    func groups(for morphology: RussianWordMorphology) -> [RussianDriftGroup] {
        var groups: [RussianDriftGroup] = []

        let stem = morphology.searchStem.lowercased()
        if stem.count >= 3 {
            let phrases = savedPhrases(matchingStem: stem, surface: morphology.surface)
            if !phrases.isEmpty {
                groups.append(
                    RussianDriftGroup(
                        title: "Saved phrases with \(stem)-",
                        suggestions: phrases
                    )
                )
            }
        }

        if let family = rootFamily(for: morphology) {
            groups.append(family)
        }

        return groups
    }

    // MARK: - Saved phrases

    private func savedPhrases(matchingStem stem: String, surface: String) -> [RussianDriftSuggestion] {
        var seen = Set<String>()

        return PhraseStore.shared.phrases.compactMap { phrase -> RussianDriftSuggestion? in
            guard phrase.playbackSourceLanguage == "ru" else { return nil }

            let text = phrase.hanzi.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty,
                  text.lowercased() != surface.lowercased() else { return nil }
            guard phraseContainsStem(text, stem: stem) else { return nil }

            if let badge = phrase.naturalnessBadge,
               badge.localizedCaseInsensitiveContains("Gibberish") ||
               badge.localizedCaseInsensitiveContains("Crap") {
                return nil
            }

            guard seen.insert(text).inserted else { return nil }

            let gloss = phrase.translation.trimmingCharacters(in: .whitespacesAndNewlines)
            return RussianDriftSuggestion(
                word: text,
                gloss: gloss.isEmpty ? nil : gloss,
                example: nil
            )
        }
        .sorted { lhs, rhs in
            if lhs.word.count != rhs.word.count { return lhs.word.count < rhs.word.count }
            return lhs.word < rhs.word
        }
        .prefix(8)
        .map { $0 }
    }

    private func phraseContainsStem(_ text: String, stem: String) -> Bool {
        let tokens = text
            .components(separatedBy: CharacterSet.letters.inverted)
            .filter { !$0.isEmpty }
        return tokens.contains { token in
            token.lowercased().contains(stem)
        }
    }

    // MARK: - Root families

    private func rootFamily(for morphology: RussianWordMorphology) -> RussianDriftGroup? {
        let candidates = [morphology.lemma, morphology.surface]
            .map { $0.lowercased() }

        for entry in Self.rootFamilies {
            guard candidates.contains(where: { $0.contains(entry.root) }) else { continue }

            let words = entry.words.filter { pair in
                let lower = pair.0.lowercased()
                return lower != morphology.lemma.lowercased() &&
                       lower != morphology.surface.lowercased()
            }
            guard !words.isEmpty else { continue }

            return RussianDriftGroup(
                title: "Root family · \(entry.root)-",
                suggestions: words.map { pair in
                    RussianDriftSuggestion(word: pair.0, gloss: pair.1, example: nil)
                }
            )
        }
        return nil
    }

    /// Curated by hand so the family is reliable. Roots are matched as
    /// substrings of the lemma, longest root first.
    private static let rootFamilies: [(root: String, words: [(String, String)])] = [
        ("говор", [
            ("разговор", "conversation"),
            ("договор", "contract, agreement"),
            ("поговорка", "proverb"),
            ("разговаривать", "to talk"),
            ("заговор", "plot, conspiracy")
        ]),
        ("пис", [
            ("писатель", "writer"),
            ("письмо", "letter"),
            ("запись", "note, recording"),
            ("переписка", "correspondence"),
            ("описание", "description")
        ]),
        ("чит", [
            ("читатель", "reader"),
            ("чтение", "reading"),
            ("прочитать", "to read through"),
            ("почитать", "to read for a while"),
            ("начитанный", "well-read")
        ]),
        ("уч", [
            ("учитель", "teacher"),
            ("учёба", "studying"),
            ("учебник", "textbook"),
            ("наука", "science"),
            ("обучение", "education, training")
        ]),
        ("работ", [
            ("работа", "work"),
            ("работник", "worker"),
            ("заработок", "earnings"),
            ("обработка", "processing"),
            ("разработка", "development")
        ]),
        ("люб", [
            ("любовь", "love"),
            ("любимый", "beloved, favourite"),
            ("влюбиться", "to fall in love"),
            ("любитель", "amateur, fan")
        ]),
        ("жи", [
            ("жизнь", "life"),
            ("живой", "alive"),
            ("житель", "resident"),
            ("выжить", "to survive"),
            ("пережить", "to experience, survive")
        ]),
        ("ход", [
            ("ход", "course, movement"),
            ("выход", "exit"),
            ("вход", "entrance"),
            ("поход", "hike, campaign"),
            ("переход", "transition, crossing")
        ]),
        ("езд", [
            ("езда", "driving, riding"),
            ("поезд", "train"),
            ("поездка", "trip"),
            ("выезд", "departure"),
            ("приезд", "arrival")
        ]),
        ("слов", [
            ("слово", "word"),
            ("словарь", "dictionary"),
            ("словесный", "verbal"),
            ("пословица", "proverb"),
            ("слог", "syllable")
        ]),
        ("время", [
            ("временный", "temporary"),
            ("современный", "modern"),
            ("современник", "contemporary"),
            ("временами", "at times")
        ]),
        ("вид", [
            ("вид", "view, appearance"),
            ("видение", "vision"),
            ("очевидец", "eyewitness"),
            ("предвидеть", "to foresee"),
            ("видимо", "apparently")
        ])
    ]
}
