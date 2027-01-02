import Foundation

// Rule-based Russian morphology for the Word Explorer.
//
// This is a pattern generator, not a morphological dictionary. It derives
// regular noun, adjective, and verb forms from the citation form. The explorer
// labels the tables as regular patterns and says so when the citation form is
// not enough to pick a declension (for example soft-sign nouns).
//
// Everything here is local: no network, no bundled dictionary.

enum RussianGender {
    case masculine
    case feminine
    case neuter
    case unknown

    var englishName: String {
        switch self {
        case .masculine: return "masculine"
        case .feminine: return "feminine"
        case .neuter: return "neuter"
        case .unknown: return "gender unknown"
        }
    }
}

struct RussianMorphologyForm: Identifiable {
    let label: String
    let word: String
    let annotation: String?

    var id: String { label }
}

struct RussianMorphologyTable: Identifiable {
    let title: String
    let forms: [RussianMorphologyForm]
    let highlightedLabels: Set<String>
    let note: String?

    var id: String { title }
}

struct RussianPrefixInfo {
    let prefix: String
    let meaning: String
    let remainder: String
}

struct RussianWordMorphology {
    let surface: String
    let lemma: String
    let wordClass: RussianWordClass
    let gender: RussianGender?
    let stem: String
    let ending: String
    let endingExplanation: String
    let prefix: RussianPrefixInfo?
    let aspect: String?
    let tables: [RussianMorphologyTable]
    let caveats: [String]
    /// Stem used to search saved phrases ("говор" catches говорю/говорит/говорили).
    let searchStem: String
}

enum RussianMorphologyAnalyzer {

    // MARK: - Public entry point

    static func describe(
        surface: String,
        lemma: String?,
        wordClass: RussianWordClass?,
        caseName: String?
    ) -> RussianWordMorphology {
        let cleanSurface = surface.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerSurface = cleanSurface.lowercased()
        let resolvedClass = wordClass ?? RussianGrammarAnalyzer.classify(lowerSurface)
        let resolvedLemma: String
        if let lemma, !lemma.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedLemma = lemma.lowercased()
        } else {
            resolvedLemma = lowerSurface
        }

        switch resolvedClass {
        case .verb:
            return describeVerb(surface: cleanSurface, lemma: resolvedLemma)
        case .noun:
            return describeNoun(surface: cleanSurface, lemma: resolvedLemma, caseName: caseName)
        case .adjective, .participle, .shortAdjective:
            return describeAdjective(
                surface: cleanSurface,
                lemma: resolvedLemma,
                wordClass: resolvedClass,
                caseName: caseName
            )
        default:
            return RussianWordMorphology(
                surface: cleanSurface,
                lemma: resolvedLemma,
                wordClass: resolvedClass,
                gender: nil,
                stem: resolvedLemma,
                ending: "",
                endingExplanation: resolvedClass.englishName,
                prefix: nil,
                aspect: nil,
                tables: [],
                caveats: [],
                searchStem: resolvedLemma
            )
        }
    }

    // MARK: - Nouns

    private static func describeNoun(
        surface: String,
        lemma: String,
        caseName: String?
    ) -> RussianWordMorphology {
        let lowerLemma = lemma.lowercased()
        // A capitalised noun surface (Россия, Москва) is almost always a proper
        // noun. Keep that capitalisation in the lemma and the generated forms,
        // because "россия" reads like a spelling mistake. Verbs and adjectives
        // are left alone: a capital there is usually just sentence position.
        let preserveCase = surface.first?.isUppercase == true

        guard let paradigm = nounParadigm(for: lowerLemma) else {
            return RussianWordMorphology(
                surface: surface,
                lemma: preserveCase ? capitalizingFirst(lowerLemma) : lemma,
                wordClass: .noun,
                gender: .unknown,
                stem: preserveCase ? capitalizingFirst(lowerLemma) : lowerLemma,
                ending: "",
                endingExplanation: "citation form",
                prefix: nil,
                aspect: nil,
                tables: [],
                caveats: [
                    "Gender and declension cannot be read from this citation form, so the case table is omitted. Ask Google for the full declension."
                ],
                searchStem: nounSearchStem(lowerLemma)
            )
        }

        let lowerSurface = surface.lowercased()
        let matches = paradigm.forms.filter { $0.word.lowercased() == lowerSurface }
        let activeCases = Set(activeCases(from: caseName).map { $0.capitalized })
        var highlighted = Set(matches.map { $0.case.englishName.capitalized })
        if !activeCases.isEmpty {
            let preferred = matches.filter { activeCases.contains($0.case.englishName.capitalized) }
            if !preferred.isEmpty {
                highlighted = Set(preferred.map { $0.case.englishName.capitalized })
            } else {
                // Trust the sentence analysis even if the generated row differs
                // (irregular spelling or a case the pattern did not reproduce).
                highlighted = activeCases
            }
        }

        let matched = matches.first
        let stem = paradigm.stem
        let ending: String
        if let matched {
            ending = String(matched.word.dropFirst(stem.count))
        } else if lowerSurface.hasPrefix(stem.lowercased()) {
            ending = String(surface.dropFirst(stem.count))
        } else {
            ending = ""
        }

        let explanation: String
        if let matched {
            explanation = "\(matched.case.englishName) singular · \(paradigm.gender.englishName)"
        } else if let primary = activeCases.first {
            explanation = "\(primary) · \(paradigm.gender.englishName)"
        } else {
            explanation = "citation form · \(paradigm.gender.englishName)"
        }

        let forms = paradigm.forms.map { form in
            RussianMorphologyForm(
                label: form.case.englishName.capitalized,
                word: preserveCase ? capitalizingFirst(form.word) : form.word,
                annotation: form.annotation
            )
        }

        let singularTable = RussianMorphologyTable(
            title: "Singular · \(paradigm.classLabel)",
            forms: forms,
            highlightedLabels: highlighted,
            note: paradigm.tableNote
        )

        return RussianWordMorphology(
            surface: surface,
            lemma: preserveCase ? capitalizingFirst(lemma) : lemma,
            wordClass: .noun,
            gender: paradigm.gender,
            stem: preserveCase ? capitalizingFirst(stem) : stem,
            ending: ending,
            endingExplanation: explanation,
            prefix: nil,
            aspect: nil,
            tables: [singularTable],
            caveats: paradigm.caveats,
            searchStem: paradigm.searchStem
        )
    }

    private struct NounParadigm {
        let gender: RussianGender
        let classLabel: String
        let stem: String
        let forms: [(case: RussianCase, word: String, annotation: String?)]
        let caveats: [String]
        let tableNote: String?
        let searchStem: String
    }

    private static func nounParadigm(for lemma: String) -> NounParadigm? {
        // Irregular / underspecified citation forms. Printing a made-up
        // paradigm would teach the wrong endings, so these return nil and the
        // explorer asks Google instead.
        if lemma.hasSuffix("мя") {
            return nil
        }
        if lemma.hasSuffix("ь") {
            // Soft-sign nouns are either masculine (словарь, учитель) or
            // feminine (дверь, ночь), with different endings. The citation form
            // does not tell us which, so do not guess.
            return nil
        }

        if lemma.hasSuffix("а") {
            let stem = String(lemma.dropLast())
            let soft = stem.hasSuffix("и")
            let genitive = spellingGenitive(stem: stem)
            let instrumental = spellingInstrumental(stem: stem, feminine: true)
            let forms: [(RussianCase, String, String?)] = [
                (.nominative, stem + "а", nil),
                (.genitive, stem + genitive, nil),
                (.dative, soft ? stem + "и" : stem + "е", nil),
                (.accusative, stem + "у", nil),
                (.instrumental, stem + instrumental, nil),
                (.prepositional, soft ? stem + "и" : stem + "е", nil)
            ]
            return NounParadigm(
                gender: .feminine,
                classLabel: soft ? "feminine -ия pattern" : "feminine -а pattern",
                stem: stem,
                forms: forms,
                caveats: [
                    "Regular pattern. Some -а nouns are masculine (папа, мужчина) and decline differently."
                ],
                tableNote: nil,
                searchStem: stem
            )
        }

        if lemma.hasSuffix("я") {
            let stem = String(lemma.dropLast())
            let iya = stem.hasSuffix("и")
            let forms: [(RussianCase, String, String?)] = [
                (.nominative, stem + "я", nil),
                (.genitive, stem + "и", nil),
                (.dative, iya ? stem + "и" : stem + "е", nil),
                (.accusative, stem + "ю", nil),
                (.instrumental, stem + "ей", nil),
                (.prepositional, iya ? stem + "и" : stem + "е", nil)
            ]
            return NounParadigm(
                gender: .feminine,
                classLabel: iya ? "feminine -ия pattern" : "feminine -я pattern",
                stem: stem,
                forms: forms,
                caveats: ["Regular pattern; stress can change the spelling of some forms."],
                tableNote: nil,
                searchStem: stem
            )
        }

        if lemma.hasSuffix("о") {
            let stem = String(lemma.dropLast())
            let forms: [(RussianCase, String, String?)] = [
                (.nominative, stem + "о", nil),
                (.genitive, stem + "а", nil),
                (.dative, stem + "у", nil),
                (.accusative, stem + "о", nil),
                (.instrumental, stem + instrumentalNeuter(stem: stem), nil),
                (.prepositional, stem + "е", nil)
            ]
            return NounParadigm(
                gender: .neuter,
                classLabel: "neuter -о pattern",
                stem: stem,
                forms: forms,
                caveats: ["Regular pattern; a few neuter nouns have a different plural stem."],
                tableNote: nil,
                searchStem: stem
            )
        }

        if lemma.hasSuffix("е") {
            let stem = String(lemma.dropLast())
            let iye = stem.hasSuffix("и")
            let forms: [(RussianCase, String, String?)] = [
                (.nominative, stem + "е", nil),
                (.genitive, stem + "я", nil),
                (.dative, stem + "ю", nil),
                (.accusative, stem + "е", nil),
                (.instrumental, stem + "ем", nil),
                (.prepositional, iye ? stem + "и" : stem + "е", nil)
            ]
            return NounParadigm(
                gender: .neuter,
                classLabel: iye ? "neuter -ие pattern" : "neuter -е pattern",
                stem: stem,
                forms: forms,
                caveats: ["Regular pattern; a few neuter nouns have a different plural stem."],
                tableNote: nil,
                searchStem: stem
            )
        }

        if lemma.hasSuffix("й") {
            let stem = String(lemma.dropLast())
            let forms: [(RussianCase, String, String?)] = [
                (.nominative, stem + "й", nil),
                (.genitive, stem + "я", nil),
                (.dative, stem + "ю", nil),
                (.accusative, stem + "й", "animate: \(stem)я"),
                (.instrumental, stem + "ем", nil),
                (.prepositional, stem + "е", nil)
            ]
            return NounParadigm(
                gender: .masculine,
                classLabel: "masculine -й pattern",
                stem: stem,
                forms: forms,
                caveats: ["Regular pattern; accusative is the genitive form for animate nouns."],
                tableNote: "Accusative depends on animacy.",
                searchStem: stem
            )
        }

        // A final consonant is the regular hard masculine pattern. This is the
        // most common shape (стол, дом, президент, прогресс).
        let stem = lemma
        let forms: [(RussianCase, String, String?)] = [
            (.nominative, stem, nil),
            (.genitive, stem + "а", nil),
            (.dative, stem + "у", nil),
            (.accusative, stem, "animate: \(stem)а"),
            (.instrumental, stem + instrumentalMasculine(stem: stem), nil),
            (.prepositional, stem + "е", nil)
        ]
        return NounParadigm(
            gender: .masculine,
            classLabel: "masculine hard pattern",
            stem: stem,
            forms: forms,
            caveats: ["Regular pattern; accusative is the genitive form for animate nouns."],
            tableNote: "Accusative depends on animacy.",
            searchStem: stem
        )
    }

    private static func spellingGenitive(stem: String) -> String {
        guard let last = stem.last else { return "ы" }
        return "кгхжчшщц".contains(last) ? "и" : "ы"
    }

    private static func spellingInstrumental(stem: String, feminine: Bool) -> String {
        guard let last = stem.last else { return feminine ? "ой" : "ом" }
        let hush = "жчшщц".contains(last)
        if feminine {
            return hush ? "ей" : "ой"
        }
        return "ом"
    }

    private static func instrumentalNeuter(stem: String) -> String {
        guard let last = stem.last else { return "ом" }
        return "жчшщц".contains(last) ? "ем" : "ом"
    }

    private static func instrumentalMasculine(stem: String) -> String {
        guard let last = stem.last else { return "ом" }
        return "жчшщц".contains(last) ? "ем" : "ом"
    }

    // MARK: - Verbs

    private static func describeVerb(
        surface: String,
        lemma: String
    ) -> RussianWordMorphology {
        let reflexive = lemma.hasSuffix("ся") || lemma.hasSuffix("сь")
        let infinitive = reflexive ? String(lemma.dropLast(2)) : lemma
        let prefix = prefixInfo(for: infinitive)

        guard let paradigm = verbParadigm(for: infinitive, reflexive: reflexive) else {
            return RussianWordMorphology(
                surface: surface,
                lemma: lemma,
                wordClass: .verb,
                gender: nil,
                stem: infinitive,
                ending: reflexive ? "ся" : "",
                endingExplanation: "infinitive",
                prefix: prefix,
                aspect: aspectInfo(for: lemma),
                tables: [],
                caveats: [
                    "Irregular verb: the present-tense stem cannot be derived from the infinitive with the local rules. Ask Google for the conjugation."
                ],
                searchStem: verbSearchStem(prefix?.remainder ?? infinitive)
            )
        }

        let presentLabels = ["я", "ты", "он / она", "мы", "вы", "они"]
        let presentAnnotations = [
            "1st person singular",
            "2nd person singular",
            "3rd person singular",
            "1st person plural",
            "2nd person plural",
            "3rd person plural"
        ]
        let presentStems = [
            paradigm.firstPersonStem,
            paradigm.presentStem,
            paradigm.presentStem,
            paradigm.presentStem,
            paradigm.presentStem,
            paradigm.presentStem
        ]
        let presentSuffixes = [
            paradigm.firstPersonSingular,
            paradigm.secondPersonSingular,
            paradigm.thirdPersonSingular,
            paradigm.firstPersonPlural,
            paradigm.secondPersonPlural,
            paradigm.thirdPersonPlural
        ]
        let presentWords = (0..<6).map { index in
            presentStems[index]
                + presentSuffixes[index]
                + presentReflexiveSuffix(reflexive: reflexive, slot: index)
        }

        let pastLabels = ["он", "она", "оно", "они"]
        let pastAnnotations = ["past masculine", "past feminine", "past neuter", "past plural"]
        let pastWords = [
            paradigm.pastStem + "л" + pastReflexiveSuffix(reflexive: reflexive, slot: .masculine),
            paradigm.pastStem + "ла" + pastReflexiveSuffix(reflexive: reflexive, slot: .feminine),
            paradigm.pastStem + "ло" + pastReflexiveSuffix(reflexive: reflexive, slot: .neuter),
            paradigm.pastStem + "ли" + pastReflexiveSuffix(reflexive: reflexive, slot: .plural)
        ]

        let lowerSurface = surface.lowercased()
        var highlightedPresent = Set<String>()
        var highlightedPast = Set<String>()
        var matchedStem = paradigm.presentStem
        var matchedEnding = ""
        var matchedExplanation = "citation form"

        for (index, word) in presentWords.enumerated() where word.lowercased() == lowerSurface {
            highlightedPresent.insert(presentLabels[index])
            matchedStem = presentStems[index]
            matchedEnding = presentSuffixes[index] + presentReflexiveSuffix(reflexive: reflexive, slot: index)
            matchedExplanation = "\(presentAnnotations[index]) · present"
        }
        for (index, word) in pastWords.enumerated() where word.lowercased() == lowerSurface {
            highlightedPast.insert(pastLabels[index])
            matchedStem = paradigm.pastStem
            matchedEnding = pastWordSuffix(index)
            matchedExplanation = "\(pastAnnotations[index])"
        }

        if highlightedPresent.isEmpty && highlightedPast.isEmpty {
            if lowerSurface == lemma || lowerSurface == infinitive {
                matchedStem = String(infinitive.dropLast(2))
                matchedEnding = reflexive ? "ться" : "ть"
                matchedExplanation = "infinitive"
                if reflexive, lowerSurface.hasSuffix("сь") {
                    matchedEnding = "сь"
                }
            } else if lowerSurface.hasPrefix(paradigm.presentStem.lowercased()) {
                matchedEnding = String(surface.dropFirst(paradigm.presentStem.count))
                matchedExplanation = "ending on the present stem"
            }
        }

        let presentTable = RussianMorphologyTable(
            title: "Present (future for perfective verbs) · \(paradigm.classLabel)",
            forms: presentLabels.enumerated().map { index, label in
                RussianMorphologyForm(
                    label: label,
                    word: presentWords[index],
                    annotation: presentAnnotations[index]
                )
            },
            highlightedLabels: highlightedPresent,
            note: nil
        )

        let pastTable = RussianMorphologyTable(
            title: "Past",
            forms: pastLabels.enumerated().map { index, label in
                RussianMorphologyForm(
                    label: label,
                    word: pastWords[index],
                    annotation: pastAnnotations[index]
                )
            },
            highlightedLabels: highlightedPast,
            note: nil
        )

        var caveats = paradigm.caveats
        if reflexive {
            caveats.append("Reflexive endings -ся/-сь are added to the regular forms.")
        }
        caveats.append("Present and past forms are a regular pattern, not dictionary-verified.")

        return RussianWordMorphology(
            surface: surface,
            lemma: lemma,
            wordClass: .verb,
            gender: nil,
            stem: matchedStem,
            ending: matchedEnding,
            endingExplanation: matchedExplanation,
            prefix: prefix,
            aspect: aspectInfo(for: lemma),
            tables: [presentTable, pastTable],
            caveats: caveats,
            searchStem: verbSearchStem(prefix?.remainder ?? infinitive)
        )
    }

    private enum PastSlot {
        case masculine
        case feminine
        case neuter
        case plural
    }

    private static func presentReflexiveSuffix(reflexive: Bool, slot: Int) -> String {
        guard reflexive else { return "" }
        // Vowel-final persons take -сь; consonant-final persons take -ся.
        return (slot == 0 || slot == 4) ? "сь" : "ся"
    }

    private static func pastReflexiveSuffix(reflexive: Bool, slot: PastSlot) -> String {
        guard reflexive else { return "" }
        return slot == .masculine ? "ся" : "сь"
    }

    private static func pastWordSuffix(_ slot: Int) -> String {
        switch slot {
        case 0: return "л"
        case 1: return "ла"
        case 2: return "ло"
        default: return "ли"
        }
    }

    private struct VerbParadigm {
        let presentStem: String
        let firstPersonStem: String
        let firstPersonSingular: String
        let secondPersonSingular: String
        let thirdPersonSingular: String
        let firstPersonPlural: String
        let secondPersonPlural: String
        let thirdPersonPlural: String
        let pastStem: String
        let classLabel: String
        let caveats: [String]
    }

    private static func verbParadigm(for infinitive: String, reflexive: Bool) -> VerbParadigm? {
        if irregularVerbs.contains(infinitive) {
            return nil
        }

        let stem: String
        var first = "ю"
        var second = "ешь"
        var third = "ет"
        var firstPlural = "ем"
        var secondPlural = "ете"
        var thirdPlural = "ют"
        var label = "1st conjugation"
        var caveats: [String] = []
        var firstPersonStem: String
        var applyAlternation = false

        if infinitive.hasSuffix("овать") {
            stem = String(infinitive.dropLast(5))
            first = "ую"
            second = "уешь"
            third = "ует"
            firstPlural = "уем"
            secondPlural = "уете"
            thirdPlural = "уют"
            label = "regular -овать pattern"
        } else if infinitive.hasSuffix("евать") {
            // -евать verbs split between -ую (танцевать, ночевать) and
            // -юю (горевать, воевать). The infinitive alone does not decide,
            // so do not print a guessed paradigm.
            return nil
        } else if infinitive.hasSuffix("нуть") {
            stem = String(infinitive.dropLast(3))
            first = "у"
            second = "ешь"
            third = "ет"
            firstPlural = "ем"
            secondPlural = "ете"
            thirdPlural = "ут"
            label = "regular -нуть pattern"
        } else if infinitive.hasSuffix("ить") {
            stem = String(infinitive.dropLast(3))
            first = "ю"
            second = "ишь"
            third = "ит"
            firstPlural = "им"
            secondPlural = "ите"
            thirdPlural = "ят"
            label = "2nd conjugation (-ить)"
            applyAlternation = true
        } else if infinitive.hasSuffix("ать") {
            stem = String(infinitive.dropLast(2))
            label = "1st conjugation (-ать)"
        } else if infinitive.hasSuffix("ять") {
            stem = String(infinitive.dropLast(2))
            label = "1st conjugation (-ять)"
        } else if infinitive.hasSuffix("еть") {
            stem = String(infinitive.dropLast(3))
            label = "1st conjugation (-еть)"
        } else {
            return nil
        }

        // -ить verbs change the final stem consonant in the 1st person
        // singular only: любить -> люблю, but любишь.
        if applyAlternation, let changed = alternatedFirstPersonStem(stem) {
            firstPersonStem = changed
            caveats = [alternationNote(stem: stem, changed: changed)]
            // After a hushing consonant Russian writes -у, not -ю: прошу, плачу.
            if let last = changed.last, "жчшщ".contains(last) {
                first = "у"
            }
        } else {
            firstPersonStem = stem
        }

        // Spelling rule after ж, ч, ш, щ: write -у not -ю in the 1st person
        // singular, and -ат not -ят in the 3rd person plural (учу, учат).
        if let last = stem.last, "жчшщ".contains(last) {
            if first == "ю" { first = "у" }
            if thirdPlural == "ят" { thirdPlural = "ат" }
        }

        let pastStem = String(infinitive.dropLast(2))
        return VerbParadigm(
            presentStem: stem,
            firstPersonStem: firstPersonStem,
            firstPersonSingular: first,
            secondPersonSingular: second,
            thirdPersonSingular: third,
            firstPersonPlural: firstPlural,
            secondPersonPlural: secondPlural,
            thirdPersonPlural: thirdPlural,
            pastStem: pastStem,
            classLabel: label,
            caveats: caveats
        )
    }

    /// The 1sg form of a -ить verb replaces the final stem consonant. Returning
    /// a separate first-person stem keeps the other persons on the plain stem
    /// (люблю but любишь).
    private static func alternatedFirstPersonStem(_ stem: String) -> String? {
        guard let last = stem.last else { return nil }
        let replacements: [Character: String] = [
            "б": "бл", "п": "пл", "в": "вл", "ф": "фл", "м": "мл",
            "д": "ж", "т": "ч", "з": "ж", "с": "ш",
            "к": "ч", "г": "ж", "х": "ш"
        ]
        guard let replacement = replacements[last] else { return nil }
        let base = String(stem.dropLast())
        if stem.hasSuffix("ст") {
            return String(stem.dropLast(2)) + "щ"
        }
        if stem.hasSuffix("ск") {
            return String(stem.dropLast(2)) + "щ"
        }
        return base + replacement
    }

    private static func alternationNote(stem: String, changed: String) -> String {
        guard let last = stem.last, let changedLast = changed.last, last != changedLast else {
            return "Regular pattern. The 1st person singular may change the final consonant."
        }
        return "Regular pattern: the 1st person singular changes the final stem consonant."
    }

    private static func verbSearchStem(_ infinitive: String) -> String {
        if infinitive.hasSuffix("овать") || infinitive.hasSuffix("евать") {
            return String(infinitive.dropLast(5))
        }
        if infinitive.hasSuffix("нуть") {
            return String(infinitive.dropLast(3))
        }
        if infinitive.hasSuffix("ить") || infinitive.hasSuffix("еть") {
            return String(infinitive.dropLast(3))
        }
        if infinitive.hasSuffix("ать") || infinitive.hasSuffix("ять") ||
            infinitive.hasSuffix("ыть") || infinitive.hasSuffix("уть") ||
            infinitive.hasSuffix("оть") {
            return String(infinitive.dropLast(2))
        }
        return String(infinitive.dropLast(2))
    }

    // MARK: - Adjectives

    private static func describeAdjective(
        surface: String,
        lemma: String,
        wordClass: RussianWordClass,
        caseName: String?
    ) -> RussianWordMorphology {
        let stem = String(lemma.dropLast(2))
        let hush = hushSpelling(stem: stem)
        let soft: Bool
        if lemma.hasSuffix("ий") {
            // синий is soft (синяя) but русский is hard (русская).
            soft = !hush
        } else if lemma.hasSuffix("ый") || lemma.hasSuffix("ой") {
            soft = false
        } else {
            return RussianWordMorphology(
                surface: surface,
                lemma: lemma,
                wordClass: wordClass,
                gender: nil,
                stem: lemma,
                ending: "",
                endingExplanation: "citation form",
                prefix: nil,
                aspect: nil,
                tables: [],
                caveats: ["The citation form is not a regular adjective ending, so no table is generated."],
                searchStem: String(lemma.dropLast(min(2, lemma.count)))
            )
        }

        let forms: [(String, String)]
        if soft {
            forms = [
                ("masculine", lemma),
                ("feminine", stem + "яя"),
                ("neuter", stem + "ее"),
                ("plural", stem + "ие")
            ]
        } else {
            let plural = hushSpelling(stem: stem) ? stem + "ие" : stem + "ые"
            forms = [
                ("masculine", lemma),
                ("feminine", stem + "ая"),
                ("neuter", stem + "ое"),
                ("plural", plural)
            ]
        }

        let lowerSurface = surface.lowercased()
        let highlighted = Set(forms.filter { $0.1.lowercased() == lowerSurface }.map { $0.0 })
        let table = RussianMorphologyTable(
            title: "Nominative forms · regular adjective pattern",
            forms: forms.map { RussianMorphologyForm(label: $0.0, word: $0.1, annotation: nil) },
            highlightedLabels: highlighted,
            note: nil
        )

        let ending: String
        let explanation: String
        if lowerSurface.hasPrefix(stem.lowercased()) {
            ending = String(surface.dropFirst(stem.count))
            explanation = caseName ?? "agrees with the noun"
        } else {
            ending = ""
            explanation = "citation form"
        }

        return RussianWordMorphology(
            surface: surface,
            lemma: lemma,
            wordClass: wordClass,
            gender: highlighted.contains("feminine") ? .feminine : nil,
            stem: stem,
            ending: ending,
            endingExplanation: explanation,
            prefix: nil,
            aspect: nil,
            tables: [table],
            caveats: ["Regular pattern; the table shows nominative forms only."],
            searchStem: stem
        )
    }

    // MARK: - Aspect

    private static let aspectPairs: [(imperfective: String, perfective: String)] = [
        ("говорить", "сказать"),
        ("понимать", "понять"),
        ("читать", "прочитать"),
        ("делать", "сделать"),
        ("писать", "написать"),
        ("видеть", "увидеть"),
        ("смотреть", "посмотреть"),
        ("идти", "пойти"),
        ("ехать", "поехать"),
        ("брать", "взять"),
        ("давать", "дать"),
        ("покупать", "купить"),
        ("спрашивать", "спросить"),
        ("отвечать", "ответить"),
        ("начинать", "начать"),
        ("заканчивать", "закончить"),
        ("учить", "выучить"),
        ("работать", "поработать"),
        ("жить", "пожить"),
        ("есть", "съесть"),
        ("пить", "выпить"),
        ("звонить", "позвонить"),
        ("любить", "полюбить"),
        ("писать", "написать")
    ]

    private static func aspectInfo(for lemma: String) -> String? {
        for pair in aspectPairs {
            if lemma == pair.imperfective {
                return "imperfective · pair: \(pair.perfective)"
            }
            if lemma == pair.perfective {
                return "perfective · pair: \(pair.imperfective)"
            }
        }
        return nil
    }

    // MARK: - Prefixes

    private static let prefixMeanings: [(prefix: String, meaning: String)] = [
        ("пере", "re- / across / over"),
        ("пред", "before / fore-"),
        ("при", "arrival / attaching to"),
        ("про", "through / past"),
        ("пре", "over / very (often lexicalized)"),
        ("под", "under / up to"),
        ("над", "above"),
        ("раз", "apart / un- / dispersion"),
        ("рас", "apart / un- / dispersion"),
        ("без", "without"),
        ("воз", "up / re-"),
        ("низ", "down"),
        ("вы", "out / completion"),
        ("из", "out of"),
        ("от", "away / off"),
        ("до", "up to / completion"),
        ("за", "behind / begin / beyond"),
        ("на", "onto / accumulation"),
        ("по", "a bit / for a while / along"),
        ("об", "around / about"),
        ("у", "away / completion"),
        ("с", "together / down / completion")
    ]

    private static let baseVerbs: Set<String> = [
        "говорить", "делать", "писать", "читать", "смотреть", "видеть", "ходить",
        "ехать", "бежать", "лететь", "плыть", "учить", "знакомить", "ставить",
        "держать", "брать", "взять", "давать", "дать", "жить", "пить", "есть",
        "спать", "работать", "думать", "знать", "играть", "петь", "танцевать",
        "рисовать", "строить", "крыть", "бить", "варить", "готовить", "платить",
        "просить", "купить", "менять", "помнить", "забыть", "считать", "слушать",
        "слышать", "носить", "водить", "мыть", "шить", "лить", "вить"
    ]

    private static let lexicalizedPrefixVerbs: Set<String> = [
        "забыть", "забывать", "продать", "продавать", "предать", "издать",
        "создать", "сознавать", "открыть", "понять", "принять", "занять",
        "обнять", "снять", "поднять"
    ]

    private static func prefixInfo(for infinitive: String) -> RussianPrefixInfo? {
        let lower = infinitive.lowercased()
        guard !lexicalizedPrefixVerbs.contains(lower) else { return nil }

        let sorted = prefixMeanings.sorted { $0.prefix.count > $1.prefix.count }
        for entry in sorted {
            guard lower.hasPrefix(entry.prefix) else { continue }
            guard lower.count >= entry.prefix.count + 4 else { continue }
            let remainder = String(lower.dropFirst(entry.prefix.count))
            let bare = stripReflexive(remainder)
            if baseVerbs.contains(remainder) || baseVerbs.contains(bare) {
                return RussianPrefixInfo(
                    prefix: entry.prefix,
                    meaning: entry.meaning,
                    remainder: remainder
                )
            }
        }
        return nil
    }

    private static func stripReflexive(_ value: String) -> String {
        if value.hasSuffix("ся") || value.hasSuffix("сь") {
            return String(value.dropLast(2))
        }
        return value
    }

    // MARK: - Irregular sets

    private static let irregularVerbs: Set<String> = [
        // Suppletive or stem-changing verbs.
        "быть", "дать", "есть", "хотеть", "мочь", "идти", "ехать", "петь",
        "пить", "бить", "лить", "вить", "шить", "жить", "плыть", "стать",
        "встать", "брать", "взять", "ждать", "сосать", "класть", "лезть",
        "нести", "везти", "вести", "цвести", "печь", "течь", "мочь",
        // -ать verbs whose present stem drops -а- or changes the consonant.
        "писать", "искать", "плакать", "махать", "казаться", "вязать",
        "резать", "лизать", "шептать", "прятать", "колебать", "дремать",
        "метать", "клеветать", "слышать", "держать", "дышать", "гнать",
        // -еть verbs that belong to the 2nd conjugation.
        "смотреть", "видеть", "терпеть", "обидеть", "ненавидеть",
        "зависеть", "вертеть"
    ]

    // MARK: - Helpers

    private static func activeCases(from caseName: String?) -> Set<String> {
        guard let caseName, !caseName.isEmpty else { return [] }
        let names = caseName
            .split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        return Set(names)
    }

    private static func nounSearchStem(_ lemma: String) -> String {
        guard let last = lemma.last else { return lemma }
        if "аяоеёиыуэюьй".contains(last) {
            return String(lemma.dropLast())
        }
        return lemma
    }

    /// Uppercase only the first character, leaving the rest of the word alone.
    /// Used to keep proper-noun capitalisation in the explorer display.
    private static func capitalizingFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return String(first).uppercased() + text.dropFirst()
    }

    private static func hushSpelling(stem: String) -> Bool {
        guard let last = stem.last else { return false }
        return "жчшщц".contains(last)
    }
}
