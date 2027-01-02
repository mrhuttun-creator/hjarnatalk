import Foundation

// A deliberately small, hand-encoded Russian grammar spike.
//
// It is not a morphological dictionary. It combines:
//   * a preposition -> governed case table,
//   * ending tables for nouns, adjectives/participles, and pronouns,
//   * a tiny seed lexicon used only to demonstrate lemma/stem collisions.
//
// The seed is what lets the spike distinguish "дом" (citation form, "-ом" is
// part of the stem) from "столом" (стол + -ом, instrumental). A production
// version should replace the seed with a real lemma lexicon.

enum RussianCase: String, CaseIterable {
    case nominative
    case genitive
    case dative
    case accusative
    case instrumental
    case prepositional

    var englishName: String {
        switch self {
        case .nominative: return "nominative"
        case .genitive: return "genitive"
        case .dative: return "dative"
        case .accusative: return "accusative"
        case .instrumental: return "instrumental"
        case .prepositional: return "prepositional"
        }
    }

    var russianName: String {
        switch self {
        case .nominative: return "именительный"
        case .genitive: return "родительный"
        case .dative: return "дательный"
        case .accusative: return "винительный"
        case .instrumental: return "творительный"
        case .prepositional: return "предложный"
        }
    }
}

enum RussianWordClass: String {
    case noun
    case adjective
    case participle
    case pronoun
    case verb
    case adverb
    case preposition
    case conjunction
    case particle
    case numeral
    case shortAdjective
    case unknown

    var englishName: String {
        switch self {
        case .noun: return "noun"
        case .adjective: return "adjective"
        case .participle: return "participle"
        case .pronoun: return "pronoun"
        case .verb: return "verb"
        case .adverb: return "adverb"
        case .preposition: return "preposition"
        case .conjunction: return "conjunction"
        case .particle: return "particle"
        case .numeral: return "numeral"
        case .shortAdjective: return "short adjective"
        case .unknown: return "unknown"
        }
    }
}

struct RussianPrepositionRule {
    let cases: [RussianCase]
    let ambiguous: Bool
    let note: String?
}

struct RussianEndingPattern {
    let suffix: String
    let cases: [RussianCase]
    let confidence: Double
}

struct RussianCaseGuess {
    /// Most likely case first; any further entries are alternatives.
    let cases: [RussianCase]
    let confidence: Double
    let evidence: [String]

    var primary: RussianCase { cases.first ?? .nominative }
}

struct RussianWordAnalysis {
    let surface: String
    let lemma: String?
    let wordClass: RussianWordClass
    let preposition: String?
    let guess: RussianCaseGuess?
    let note: String?
}

struct RussianLexiconEntry {
    let lemma: String
    let wordClass: RussianWordClass
}

/// A per-token hint from Apple's NLTagger. The lemma is trusted as a
/// generalization signal; the lexical class is only a fallback for words the
/// suffix rules cannot classify, because NLTagger's Russian POS output is noisy.
struct RussianTokenHint {
    let lemma: String?
    let wordClass: RussianWordClass?

    init(lemma: String? = nil, wordClass: RussianWordClass? = nil) {
        self.lemma = lemma
        self.wordClass = wordClass
    }
}

enum RussianGrammarAnalyzer {

    // MARK: - Preposition -> case

    static let prepositions: [String: RussianPrepositionRule] = [
        // One-case prepositions.
        "без": .init(cases: [.genitive], ambiguous: false, note: "genitive: without"),
        "для": .init(cases: [.genitive], ambiguous: false, note: "genitive: for"),
        "до": .init(cases: [.genitive], ambiguous: false, note: "genitive: up to / before"),
        "из": .init(cases: [.genitive], ambiguous: false, note: "genitive: out of / from"),
        "от": .init(cases: [.genitive], ambiguous: false, note: "genitive: away from"),
        "у": .init(cases: [.genitive], ambiguous: false, note: "genitive: by / at someone"),
        "около": .init(cases: [.genitive], ambiguous: false, note: "genitive: near / about"),
        "после": .init(cases: [.genitive], ambiguous: false, note: "genitive: after"),
        "вокруг": .init(cases: [.genitive], ambiguous: false, note: "genitive: around"),
        "кроме": .init(cases: [.genitive], ambiguous: false, note: "genitive: except"),
        "ради": .init(cases: [.genitive], ambiguous: false, note: "genitive: for the sake of"),

        "к": .init(cases: [.dative], ambiguous: false, note: "dative: towards / to"),
        "по": .init(cases: [.dative], ambiguous: false, note: "dative: along / by; a few fixed phrases differ"),
        "благодаря": .init(cases: [.dative], ambiguous: false, note: "dative: thanks to"),
        "согласно": .init(cases: [.dative], ambiguous: false, note: "dative: according to"),
        "вопреки": .init(cases: [.dative], ambiguous: false, note: "dative: despite"),

        "над": .init(cases: [.instrumental], ambiguous: false, note: "instrumental: above"),
        "перед": .init(cases: [.instrumental], ambiguous: false, note: "instrumental: in front of / before"),
        "между": .init(cases: [.instrumental], ambiguous: false, note: "instrumental: between"),
        "при": .init(cases: [.prepositional], ambiguous: false, note: "prepositional: in the presence of / attached to"),

        "о": .init(cases: [.prepositional], ambiguous: false, note: "prepositional: about"),
        "об": .init(cases: [.prepositional], ambiguous: false, note: "prepositional: about"),
        "обо": .init(cases: [.prepositional], ambiguous: false, note: "prepositional: about"),
        "про": .init(cases: [.accusative], ambiguous: false, note: "accusative: about / concerning"),
        "через": .init(cases: [.accusative], ambiguous: false, note: "accusative: through / across"),
        "сквозь": .init(cases: [.accusative], ambiguous: false, note: "accusative: through"),

        // Two-case prepositions: meaning/context decides.
        "в": .init(cases: [.accusative, .prepositional], ambiguous: true,
                   note: "accusative = direction; prepositional = location"),
        "на": .init(cases: [.accusative, .prepositional], ambiguous: true,
                    note: "accusative = direction; prepositional = location"),
        "с": .init(cases: [.genitive, .instrumental], ambiguous: true,
                   note: "genitive = from; instrumental = with"),
        "со": .init(cases: [.genitive, .instrumental], ambiguous: true,
                    note: "genitive = from; instrumental = with"),
        "за": .init(cases: [.accusative, .instrumental], ambiguous: true,
                    note: "accusative = behind (motion); instrumental = behind (place)"),
        "под": .init(cases: [.accusative, .instrumental], ambiguous: true,
                     note: "accusative = under (motion); instrumental = under (place)")
    ]

    // MARK: - Ending tables

    // Sorted longest-suffix first so "-ому" wins over "-ом".
    static let nounEndings: [RussianEndingPattern] = [
        .init(suffix: "ами", cases: [.instrumental], confidence: 0.90),
        .init(suffix: "ями", cases: [.instrumental], confidence: 0.90),
        .init(suffix: "ом", cases: [.instrumental], confidence: 0.85),
        .init(suffix: "ем", cases: [.instrumental], confidence: 0.80),
        .init(suffix: "ой", cases: [.instrumental], confidence: 0.75),
        .init(suffix: "ей", cases: [.instrumental, .genitive], confidence: 0.55),
        .init(suffix: "ью", cases: [.instrumental], confidence: 0.90),
        .init(suffix: "е", cases: [.prepositional], confidence: 0.65),
        .init(suffix: "и", cases: [.prepositional, .genitive], confidence: 0.50),
        .init(suffix: "у", cases: [.accusative, .dative], confidence: 0.50),
        .init(suffix: "ю", cases: [.accusative, .dative], confidence: 0.50),
        .init(suffix: "а", cases: [.nominative], confidence: 0.60),
        .init(suffix: "я", cases: [.nominative, .genitive], confidence: 0.55),
        .init(suffix: "ы", cases: [.genitive, .nominative], confidence: 0.55),
        .init(suffix: "ь", cases: [.nominative, .accusative], confidence: 0.45),
        .init(suffix: "о", cases: [.nominative, .accusative], confidence: 0.55)
    ]

    static let adjectiveEndings: [RussianEndingPattern] = [
        .init(suffix: "ыми", cases: [.instrumental], confidence: 0.90),
        .init(suffix: "ими", cases: [.instrumental], confidence: 0.90),
        .init(suffix: "ого", cases: [.genitive], confidence: 0.90),
        .init(suffix: "его", cases: [.genitive], confidence: 0.90),
        .init(suffix: "ому", cases: [.dative], confidence: 0.90),
        .init(suffix: "ему", cases: [.dative], confidence: 0.90),
        .init(suffix: "ым", cases: [.instrumental], confidence: 0.85),
        .init(suffix: "им", cases: [.instrumental], confidence: 0.85),
        .init(suffix: "ом", cases: [.prepositional], confidence: 0.85),
        .init(suffix: "ем", cases: [.prepositional], confidence: 0.80),
        .init(suffix: "ая", cases: [.nominative], confidence: 0.85),
        .init(suffix: "яя", cases: [.nominative], confidence: 0.85),
        .init(suffix: "ую", cases: [.accusative], confidence: 0.90),
        .init(suffix: "юю", cases: [.accusative], confidence: 0.90),
        .init(suffix: "ые", cases: [.nominative], confidence: 0.80),
        .init(suffix: "ие", cases: [.nominative], confidence: 0.80),
        .init(suffix: "ых", cases: [.genitive, .prepositional], confidence: 0.60),
        .init(suffix: "их", cases: [.genitive, .prepositional], confidence: 0.60),
        .init(suffix: "ой", cases: [.genitive, .dative, .instrumental, .prepositional], confidence: 0.35),
        .init(suffix: "ей", cases: [.genitive, .dative, .instrumental, .prepositional], confidence: 0.35)
    ]

    static let pronounEndings: [RussianEndingPattern] = [
        .init(suffix: "ого", cases: [.genitive], confidence: 0.85),
        .init(suffix: "его", cases: [.genitive], confidence: 0.85),
        .init(suffix: "ому", cases: [.dative], confidence: 0.85),
        .init(suffix: "ему", cases: [.dative], confidence: 0.85),
        .init(suffix: "ом", cases: [.prepositional], confidence: 0.80),
        .init(suffix: "ем", cases: [.prepositional], confidence: 0.65),
        .init(suffix: "им", cases: [.instrumental], confidence: 0.75)
    ]

    /// Specific pronoun forms whose ending table would lie.
    static let pronounForms: [String: [RussianCase]] = [
        "том": [.prepositional],
        "этом": [.prepositional],
        "нём": [.prepositional],
        "тем": [.instrumental],
        "этим": [.instrumental],
        "того": [.genitive],
        "этого": [.genitive],
        "тому": [.dative],
        "этому": [.dative],
        "тот": [.nominative],
        "этот": [.nominative],
        "та": [.nominative],
        "эта": [.nominative],
        "то": [.nominative, .accusative],
        "это": [.nominative, .accusative],

        // Personal pronouns. These are closed-class forms, so listing them is
        // grammar, not a lexicon: the ending tables would misread most of them.
        "я": [.nominative],
        "ты": [.nominative],
        "он": [.nominative],
        "она": [.nominative],
        "оно": [.nominative],
        "мы": [.nominative],
        "вы": [.nominative],
        "они": [.nominative],
        "меня": [.genitive, .accusative],
        "тебя": [.genitive, .accusative],
        "его": [.genitive, .accusative],
        "её": [.genitive, .accusative],
        "нас": [.genitive, .accusative],
        "вас": [.genitive, .accusative],
        "их": [.genitive, .accusative],
        "мне": [.dative, .prepositional],
        "тебе": [.dative, .prepositional],
        "ему": [.dative],
        "ей": [.genitive, .dative, .instrumental],
        "нам": [.dative, .instrumental],
        "вам": [.dative, .instrumental],
        "им": [.dative, .instrumental],
        "мной": [.instrumental],
        "тобой": [.instrumental],
        "ней": [.genitive, .dative, .instrumental, .prepositional],
        "ним": [.dative, .instrumental, .prepositional],
        "ними": [.instrumental],
        "них": [.genitive, .accusative, .prepositional]
    ]

    // MARK: - Exception seed

    // NLTagger supplies the lemma for ordinary words. This seed only holds the
    // cases where NLTagger's lemma/class is wrong or genuinely ambiguous, so it
    // stays small instead of growing into a dictionary.
    static let lexicon: [String: RussianLexiconEntry] = [
        "эта": .init(lemma: "этот", wordClass: .pronoun),
        "и": .init(lemma: "и", wordClass: .conjunction),
        "что": .init(lemma: "что", wordClass: .conjunction),
        "их": .init(lemma: "они", wordClass: .pronoun),
        "потом": .init(lemma: "потом", wordClass: .adverb),

        // Common adverbs whose endings look nominal. NLTagger does not help
        // here: it tags "Здесь" as an adjective in running Russian.
        "здесь": .init(lemma: "здесь", wordClass: .adverb),
        "сейчас": .init(lemma: "сейчас", wordClass: .adverb),
        "теперь": .init(lemma: "теперь", wordClass: .adverb),
        "очень": .init(lemma: "очень", wordClass: .adverb),
        "уже": .init(lemma: "уже", wordClass: .adverb),
        "ещё": .init(lemma: "ещё", wordClass: .adverb),
        "всегда": .init(lemma: "всегда", wordClass: .adverb),
        "никогда": .init(lemma: "никогда", wordClass: .adverb),
        "тоже": .init(lemma: "тоже", wordClass: .adverb),
        "также": .init(lemma: "также", wordClass: .adverb),
        "можно": .init(lemma: "можно", wordClass: .adverb),
        "нужно": .init(lemma: "нужно", wordClass: .adverb),
        "потому": .init(lemma: "потому", wordClass: .adverb),
        "поэтому": .init(lemma: "поэтому", wordClass: .adverb),

        "знаком": .init(lemma: "знакомый", wordClass: .shortAdjective),
        "достигнутом": .init(lemma: "достигнутый", wordClass: .participle)
    ]

    // MARK: - Analysis

    /// Public, single-word classification for callers that only have a token
    /// (for example the Word Explorer when a Cyrillic token is clicked from a
    /// Chinese breakdown).
    static func classify(_ token: String) -> RussianWordClass {
        resolvedClass(for: token.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func analyze(
        _ sentence: String,
        hints: [String: RussianTokenHint] = [:]
    ) -> [RussianWordAnalysis] {
        let surfaces = tokenize(sentence)
        let tokens = surfaces.map { $0.lowercased() }
        let capitalized = surfaces.map { $0.first?.isUppercase == true }
        let classes = resolvedClasses(for: tokens, hints: hints, capitalized: capitalized)

        var output: [RussianWordAnalysis] = []

        for index in tokens.indices {
            let token = tokens[index]
            let surface = surfaces[index]
            let entry = lexicon[token]
            let hint = hints[token]
            let lemma = entry?.lemma ?? hint?.lemma
            let wordClass = classes[index]

            if wordClass == .preposition {
                output.append(
                    RussianWordAnalysis(
                        surface: surface,
                        lemma: token,
                        wordClass: .preposition,
                        preposition: nil,
                        guess: nil,
                        note: prepositions[token]?.note
                    )
                )
                continue
            }

            if [.verb, .conjunction, .particle, .adverb, .numeral].contains(wordClass) {
                output.append(
                    RussianWordAnalysis(
                        surface: surface,
                        lemma: lemma,
                        wordClass: wordClass,
                        preposition: nil,
                        guess: nil,
                        note: noCaseNote(for: wordClass, token: token)
                    )
                )
                continue
            }

            if wordClass == .shortAdjective {
                output.append(
                    RussianWordAnalysis(
                        surface: surface,
                        lemma: lemma,
                        wordClass: .shortAdjective,
                        preposition: nil,
                        guess: nil,
                        note: "short adjective: no case ending; final letters belong to the stem"
                    )
                )
                continue
            }

            let prep = precedingPreposition(before: index, tokens: tokens, classes: classes)
            let prepRule = prep.flatMap { prepositions[$0] }
            let isCitationForm = lemma.map { token == $0.lowercased() } ?? false

            let guess: RussianCaseGuess?
            let note: String?

            if isCitationForm {
                (guess, note) = citationFormGuess(
                    token: token,
                    wordClass: wordClass,
                    prep: prep,
                    prepRule: prepRule,
                    lemma: lemma
                )
            } else {
                (guess, note) = inflectedFormGuess(
                    token: token,
                    wordClass: wordClass,
                    prep: prep,
                    prepRule: prepRule,
                    previousClass: index > 0 ? classes[index - 1] : nil
                )
            }

            output.append(
                RussianWordAnalysis(
                    surface: surface,
                    lemma: lemma,
                    wordClass: wordClass,
                    preposition: prep,
                    guess: guess,
                    note: note
                )
            )
        }

        return output
    }

    // MARK: - Case logic

    private static func citationFormGuess(
        token: String,
        wordClass: RussianWordClass,
        prep: String?,
        prepRule: RussianPrepositionRule?,
        lemma: String?
    ) -> (RussianCaseGuess?, String?) {
        // A citation form normally carries no case ending. Its possible cases
        // depend on the word class and the final letter.
        let possible: [RussianCase]
        switch wordClass {
        case .noun:
            if token.hasSuffix("а") || token.hasSuffix("я") {
                possible = [.nominative]                  // feminine -а/-я: acc is -у/-ю
            } else if token.hasSuffix("о") || token.hasSuffix("е") {
                possible = [.nominative, .accusative]     // neuter: nom == acc
            } else {
                possible = [.nominative, .accusative]     // masc inanimate: nom == acc
            }
        case .adjective, .participle:
            possible = [.nominative]
        case .pronoun:
            possible = pronounForms[token] ?? [.nominative]
        default:
            possible = [.nominative]
        }

        guard let prep, let prepRule else {
            let confidence = possible.count == 1 ? 0.90 : 0.75
            let note: String
            if wordClass == .noun, token.hasSuffix("ом") {
                note = "surface equals the dictionary form: -ом belongs to the stem, not a case ending"
            } else {
                note = "surface equals the dictionary form; no preposition governs it"
            }
            return (
                RussianCaseGuess(
                    cases: possible,
                    confidence: confidence,
                    evidence: ["surface == lemma \(lemma ?? token)"]
                ),
                note
            )
        }

        let overlap = possible.filter { prepRule.cases.contains($0) }
        if !overlap.isEmpty {
            return (
                RussianCaseGuess(
                    cases: overlap,
                    confidence: 0.80,
                    evidence: [
                        "preposition \(prep) -> \(names(prepRule.cases))",
                        "citation form can serve as \(names(overlap))"
                    ]
                ),
                "citation form used after \(prep); the form is identical, so context decides"
            )
        }

        return (
            RussianCaseGuess(
                cases: prepRule.cases,
                confidence: 0.35,
                evidence: [
                    "preposition \(prep) -> \(names(prepRule.cases))",
                    "but the surface is the citation form, which does not match"
                ]
            ),
            "the citation form does not match the case \(prep) normally governs; check the sentence"
        )
    }

    private static func inflectedFormGuess(
        token: String,
        wordClass: RussianWordClass,
        prep: String?,
        prepRule: RussianPrepositionRule?,
        previousClass: RussianWordClass?
    ) -> (RussianCaseGuess?, String?) {
        let endingGuess = endingGuess(for: token, wordClass: wordClass)

        guard let prep, let prepRule else {
            guard let endingGuess else { return (nil, nil) }
            // Noun + noun usually forms a genitive chain in Russian:
            // президент Китая, уровень владения. Promote genitive when the
            // ending supports it and the previous word is a noun.
            if previousClass == .noun, endingGuess.cases.contains(.genitive) {
                let confidence = min(0.90, max(0.70, endingGuess.confidence + 0.15))
                let genitive = RussianCaseGuess(
                    cases: [.genitive] + endingGuess.cases.filter { $0 != .genitive },
                    confidence: confidence,
                    evidence: endingGuess.evidence + ["preceded by a noun -> dependent genitive"]
                )
                return (genitive, "likely genitive: dependent noun after a noun")
            }
            var note: String?
            if endingGuess.primary == .instrumental, wordClass == .noun {
                note = "no governing preposition in the window; instrumental by ending (often governed by a preceding noun or verb)"
            }
            return (endingGuess, note)
        }

        if let endingGuess,
           let shared = endingGuess.cases.first(where: { prepRule.cases.contains($0) }) {
            // An unambiguous preposition plus an agreeing ending is strong
            // evidence. For an ambiguous preposition (в/на, с, за, под) the
            // ending settles it, but keep the remaining readings visible.
            let confidence: Double
            let cases: [RussianCase]
            if prepRule.ambiguous {
                confidence = min(0.90, max(0.70, endingGuess.confidence + 0.25))
                cases = [shared] + endingGuess.cases.filter { $0 != shared }
            } else {
                confidence = min(0.95, max(0.85, endingGuess.confidence + 0.20))
                cases = [shared]
            }
            return (
                RussianCaseGuess(
                    cases: cases,
                    confidence: confidence,
                    evidence: [
                        "preposition \(prep) -> \(names(prepRule.cases))",
                        "ending -\(endingSuffix(token, for: wordClass)) -> \(names(endingGuess.cases))"
                    ]
                ),
                prepRule.ambiguous ? "resolved the ambiguous preposition \(prep) from the ending" : nil
            )
        }

        if prepRule.cases.count == 1 {
            return (
                RussianCaseGuess(
                    cases: prepRule.cases,
                    confidence: 0.55,
                    evidence: [
                        "preposition \(prep) -> \(names(prepRule.cases))",
                        "ending does not clearly match; trust the preposition"
                    ]
                ),
                "ending looks irregular for \(prep); preposition governs \(names(prepRule.cases))"
            )
        }

        return (
            RussianCaseGuess(
                cases: prepRule.cases,
                confidence: 0.35,
                evidence: [
                    "ambiguous preposition \(prep) -> \(names(prepRule.cases))",
                    "ending did not disambiguate"
                ]
            ),
            "ambiguous: context is needed; use the Google AI lookup"
        )
    }

    private static func endingGuess(
        for token: String,
        wordClass: RussianWordClass
    ) -> RussianCaseGuess? {
        switch wordClass {
        case .pronoun:
            if let cases = pronounForms[token] {
                return RussianCaseGuess(
                    cases: cases,
                    confidence: 0.90,
                    evidence: ["pronoun form \(token)"]
                )
            }
            return patternGuess(token, patterns: pronounEndings, label: "pronoun ending")
        case .noun:
            return patternGuess(token, patterns: nounEndings, label: "noun ending")
        case .adjective, .participle:
            return patternGuess(token, patterns: adjectiveEndings, label: "adjective/participle ending")
        default:
            return nil
        }
    }

    private static func patternGuess(
        _ token: String,
        patterns: [RussianEndingPattern],
        label: String
    ) -> RussianCaseGuess? {
        guard let pattern = patterns.first(where: {
            token.hasSuffix($0.suffix) && token.count > $0.suffix.count
        }) else { return nil }

        return RussianCaseGuess(
            cases: pattern.cases,
            confidence: pattern.confidence,
            evidence: ["\(label) -\(pattern.suffix)"]
        )
    }

    private static func endingSuffix(_ token: String, for wordClass: RussianWordClass) -> String {
        let patterns: [RussianEndingPattern]
        switch wordClass {
        case .noun: patterns = nounEndings
        case .adjective, .participle: patterns = adjectiveEndings
        case .pronoun: patterns = pronounEndings
        default: patterns = nounEndings
        }
        return patterns.first(where: {
            token.hasSuffix($0.suffix) && token.count > $0.suffix.count
        })?.suffix ?? "?"
    }

    // MARK: - Helpers

    private static func resolvedClasses(
        for tokens: [String],
        hints: [String: RussianTokenHint],
        capitalized: [Bool]
    ) -> [RussianWordClass] {
        var classes = tokens.map { resolvedClass(for: $0) }

        // A capitalized non-initial word is a proper noun. This is what keeps
        // "Китая" (genitive of Китай) from matching the adjective -ая ending,
        // while NLTagger calls it a verb in this exact sentence. Behavior is
        // limited to nominal final letters so "Он" stays a pronoun.
        for index in classes.indices where index > 0 && capitalized[index] {
            let token = tokens[index]
            guard lexicon[token] == nil,
                  pronounForms[token] == nil,
                  prepositions[token] == nil,
                  let last = token.last,
                  "аяоеуюыиьй".contains(last) else { continue }
            classes[index] = .noun
        }

        // Agreement hint: an unresolved word in -ом/-ем followed by a word in
        // -е/-и is much more likely an adjective/participle in the prepositional
        // ("в большом городе") than a noun in the instrumental. A bare
        // "столом" has no such follower and stays a noun.
        for index in classes.indices where classes[index] == .unknown {
            let token = tokens[index]
            guard token.hasSuffix("ом") || token.hasSuffix("ем") else { continue }
            guard index + 1 < tokens.count else { continue }
            let next = tokens[index + 1]
            if next.hasSuffix("е") || next.hasSuffix("и") {
                classes[index] = .adjective
            }
        }

        // Adverbs, conjunctions, and particles carry no case. Trusting
        // NLTagger here is asymmetric: a false positive only drops a case row,
        // while a false negative invents a bogus case for здесь or хорошо.
        for index in classes.indices {
            let token = tokens[index]
            guard lexicon[token] == nil else { continue }
            guard let hintClass = hints[token]?.wordClass else { continue }
            if hintClass == .adverb || hintClass == .conjunction || hintClass == .particle {
                classes[index] = hintClass
            }
        }

        // Whatever -ом/-ем was not claimed by agreement is treated as a noun,
        // where the ending table can read it as instrumental. This runs before
        // the NLTagger fallback because NLTagger calls языком a verb.
        for index in classes.indices where classes[index] == .unknown {
            let token = tokens[index]
            if token.hasSuffix("ом") || token.hasSuffix("ем") {
                classes[index] = .noun
            }
        }

        // NLTagger's lexical class is a fallback, never an override: it is only
        // consulted for words the suffix rules could not classify. This keeps
        // its Russian POS noise (уверенность -> Verb) out of the result.
        for index in classes.indices where classes[index] == .unknown {
            if let hintClass = hints[tokens[index]]?.wordClass, hintClass != .unknown {
                classes[index] = hintClass
            }
        }

        return classes
    }

    private static func resolvedClass(for token: String) -> RussianWordClass {
        if let entry = lexicon[token] { return entry.wordClass }
        if prepositions[token] != nil { return .preposition }
        if pronounForms[token] != nil { return .pronoun }

        // Nouns in -ость/-есть end in -ть but are not infinitives. The
        // length check keeps the verb есть ("to eat") intact.
        if token.count > 4, token.hasSuffix("ость") || token.hasSuffix("есть") {
            return .noun
        }

        if token.hasSuffix("ться") || token.hasSuffix("тся") ||
            token.hasSuffix("лся") || token.hasSuffix("лась") ||
            token.hasSuffix("лось") || token.hasSuffix("лись") ||
            token.hasSuffix("ет") || token.hasSuffix("ит") ||
            token.hasSuffix("ат") || token.hasSuffix("ят") ||
            token.hasSuffix("ал") || token.hasSuffix("ил") ||
            token.hasSuffix("ть") || token.hasSuffix("л") {
            return .verb
        }

        // -ому/-ему is an adjective dative ending, but a short noun stem plus
        // dative -у can look identical (дому). Require a little stem before
        // treating it as an adjective.
        if token.hasSuffix("ого") || token.hasSuffix("его") ||
            (token.hasSuffix("ому") && token.count > 4) ||
            (token.hasSuffix("ему") && token.count > 4) ||
            token.hasSuffix("ыми") || token.hasSuffix("ими") ||
            token.hasSuffix("ый") || token.hasSuffix("ий") ||
            token.hasSuffix("ая") || token.hasSuffix("яя") ||
            token.hasSuffix("ое") || token.hasSuffix("ее") ||
            token.hasSuffix("ую") || token.hasSuffix("юю") ||
            token.hasSuffix("ых") || token.hasSuffix("их") ||
            token.hasSuffix("ым") || token.hasSuffix("им") {
            return .adjective
        }

        // Remaining word-final vowels and soft signs are overwhelmingly nouns
        // or nominal forms in running text. This is a hint, not a claim: the
        // case table and the preposition window decide the rest. -ом/-ем are
        // deliberately left unresolved for the agreement lookahead.
        if token.hasSuffix("ами") || token.hasSuffix("ями") ||
            token.hasSuffix("ой") || token.hasSuffix("ей") ||
            token.hasSuffix("ью") ||
            token.hasSuffix("а") || token.hasSuffix("я") ||
            token.hasSuffix("о") || token.hasSuffix("е") ||
            token.hasSuffix("у") || token.hasSuffix("ю") ||
            token.hasSuffix("ы") || token.hasSuffix("и") ||
            token.hasSuffix("ь") || token.hasSuffix("й") {
            return .noun
        }

        return .unknown
    }

    private static func precedingPreposition(
        before index: Int,
        tokens: [String],
        classes: [RussianWordClass]
    ) -> String? {
        var cursor = index - 1
        var inspected = 0

        while cursor >= 0, inspected < 3 {
            let wordClass = classes[cursor]
            if wordClass == .preposition {
                return tokens[cursor]
            }
            if wordClass == .verb || wordClass == .conjunction || wordClass == .particle {
                return nil
            }
            cursor -= 1
            inspected += 1
        }
        return nil
    }

    private static func noCaseNote(for wordClass: RussianWordClass, token: String) -> String? {
        switch wordClass {
        case .verb: return "verb: no nominal case"
        case .conjunction: return "conjunction: no nominal case"
        case .particle: return "particle: no nominal case"
        case .adverb: return "adverb: no nominal case; final letters are not an ending"
        case .numeral: return "numeral: case depends on the numeral class"
        default: return nil
        }
    }

    private static func tokenize(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation })
            .map(String.init)
            // Russian Area C must ignore quoted Chinese, digits, and other
            // non-Cyrillic runs instead of feeding them to the case tables.
            .filter { token in
                token.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
            }
    }

    private static func names(_ cases: [RussianCase]) -> String {
        cases.map(\.englishName).joined(separator: " / ")
    }
}
