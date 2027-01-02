import Foundation

/// One card in the Area C train. Dictionary cards are CC-CEDICT words; vault
/// cards are phrases the learner already saved. `bridge` is the character
/// shared with the previous card, and `bridgePosition` is where that
/// character sits inside the previous card's text.
struct ChineseTrainLink: Identifiable, Sendable {
    enum Source: String, Sendable {
        case dictionary
        case vault
        case sentences
    }

    let id = UUID()
    let source: Source
    let word: String
    let pinyin: String
    let gloss: String
    let bridge: String?
    let bridgePosition: Int?
    let bridgePinyin: String?
    let bridgeGloss: String?

    // Vault-only metadata.
    let phraseID: UUID?
    let translationLanguage: String?
    let generatedTranslations: [String: String]
    let naturalnessBadge: String?
    let naturalnessNote: String?
    let note: String?
    let dateAdded: Date?

    init(
        source: Source = .dictionary,
        word: String,
        pinyin: String,
        gloss: String,
        bridge: String? = nil,
        bridgePosition: Int? = nil,
        bridgePinyin: String? = nil,
        bridgeGloss: String? = nil,
        phraseID: UUID? = nil,
        translationLanguage: String? = nil,
        generatedTranslations: [String: String] = [:],
        naturalnessBadge: String? = nil,
        naturalnessNote: String? = nil,
        note: String? = nil,
        dateAdded: Date? = nil
    ) {
        self.source = source
        self.word = word
        self.pinyin = pinyin
        self.gloss = gloss
        self.bridge = bridge
        self.bridgePosition = bridgePosition
        self.bridgePinyin = bridgePinyin
        self.bridgeGloss = bridgeGloss
        self.phraseID = phraseID
        self.translationLanguage = translationLanguage
        self.generatedTranslations = generatedTranslations
        self.naturalnessBadge = naturalnessBadge
        self.naturalnessNote = naturalnessNote
        self.note = note
        self.dateAdded = dateAdded
    }
}

enum ChineseTrainSource: String, CaseIterable, Identifiable {
    case dictionary
    case sentences
    case vault

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dictionary: return "Dictionary"
        case .sentences: return "Sentences"
        case .vault: return "My phrases"
        }
    }
}

/// Shared character policy for both train sources. Function characters make
/// poor bridges because they lead into grammar rather than into words; they
/// may still appear inside a card, they just cannot be the character the
/// chain walks on.
enum ChineseTrainText {
    static let functionCharacters: Set<Character> = Set(
        "的了是着过吗呢吧啊呀嘛哦地得不也就都还很太在有无和与而但却把被给让从向对为以于这那你我他她它们个哪"
    )

    /// Number words make dull seeds (18岁 → 十八) even though they are valid
    /// dictionary entries. They are skipped when anything else is available.
    static let numeralCharacters: Set<Character> = Set(
        "〇零一二三四五六七八九十百千万亿两"
    )

    static func isHanzi(_ character: Character) -> Bool {
        ChineseDriftService.isHanzi(character)
    }

    static func isContent(_ character: Character) -> Bool {
        isHanzi(character) && !functionCharacters.contains(character)
    }

    static func contentPositions(in text: String) -> [(character: Character, position: Int)] {
        var seen: Set<Character> = []
        var result: [(Character, Int)] = []
        for (position, character) in text.enumerated() where isContent(character) {
            guard seen.insert(character).inserted else { continue }
            result.append((character, position))
        }
        return result
    }

    static func compactHanzi(_ text: String) -> String {
        String(text.filter { isHanzi($0) })
    }

    /// Splits a pinyin string into syllables. Phrase pinyin often carries a
    /// comma or period on the syllable, so punctuation is trimmed first.
    static func syllables(in pinyin: String) -> [String] {
        pinyin
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .map { $0.trimmingCharacters(in: .punctuationCharacters) }
            .filter { !$0.isEmpty }
    }

    /// The pronunciation of the character at `position`, taken from the
    /// pinyin of the whole word or phrase. Nil when the pinyin does not align
    /// one syllable per character (digits, Latin text, erhua).
    static func syllable(in text: String, pinyin: String, at position: Int) -> String? {
        let characters = Array(text)
        guard characters.indices.contains(position) else { return nil }

        let syllables = syllables(in: pinyin)
        let readablePositions = characters.indices.filter {
            characters[$0].isLetter || characters[$0].isNumber
        }
        guard readablePositions.count == syllables.count,
              let index = readablePositions.firstIndex(of: position) else {
            return nil
        }
        return syllables[index]
    }
}

/// HSK 3.0 levels 1–9, used only to rank candidate words and to choose the
/// dictionary sense that matches the word's taught pronunciation. Glosses
/// still come from CC-CEDICT, so the train has a single source of truth for
/// meaning.
enum HSKVocabulary {

    struct Word: Sendable {
        let level: Int
        let pinyin: String
        let gloss: String
    }

    static let shared: [String: Word] = load()

    private static func load() -> [String: Word] {
        guard let url = Bundle.main.url(forResource: "HSK-levels", withExtension: "txt"),
              let contents = try? String(contentsOf: url, encoding: .utf8) else {
            return [:]
        }

        var result: [String: Word] = [:]
        for line in contents.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 3, let level = Int(fields[1]) else { continue }
            let gloss = fields.count >= 4 ? String(fields[3]) : ""
            result[String(fields[0])] = Word(
                level: level,
                pinyin: String(fields[2]),
                gloss: gloss
            )
        }
        return result
    }
}

/// Train theme lexicon (`TrainThemes.txt`: theme<TAB>word). Bundled words
/// steer dictionary-train candidate ranking; a user override file with the
/// same format in Application Support/HjarnaTalk is merged in at load time.
/// Runtime stays offline — nothing is fetched or generated.
enum TrainThemes {

    static let order = ["travel", "food", "daily", "study"]

    static let titles: [String: String] = [
        "travel": "Travel",
        "food": "Food",
        "daily": "Daily",
        "study": "Study"
    ]

    static let shared: [String: Set<String>] = load()

    static func words(for theme: String?) -> Set<String> {
        guard let theme else { return [] }
        return shared[theme] ?? []
    }

    private static func load() -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]

        if let url = Bundle.main.url(forResource: "TrainThemes", withExtension: "txt"),
           let contents = try? String(contentsOf: url, encoding: .utf8) {
            absorb(contents, into: &result)
        }

        let supportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        if let overrideURL = supportDir?.appendingPathComponent("HjarnaTalk/train-themes.txt"),
           let contents = try? String(contentsOf: overrideURL, encoding: .utf8) {
            absorb(contents, into: &result)
        }

        return result
    }

    private static func absorb(_ contents: String, into result: inout [String: Set<String>]) {
        for line in contents.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 2 else { continue }
            let theme = fields[0].trimmingCharacters(in: .whitespaces)
            let word = fields[1].trimmingCharacters(in: .whitespaces)
            guard !theme.isEmpty, !word.isEmpty else { continue }
            result[theme, default: []].insert(word)
        }
    }
}

/// Sentence-level train: themed example sentences chained by a shared
/// content word, like a word-chain storytelling game. No plot is required;
/// each sentence hands a word/character to the next and a small random
/// story emerges. The pool is bundled (`TrainThemeSentences.txt`), so this
/// stays deterministic and offline — AI may *author* sentences, but the
/// runtime steering is a local scoring pass over reviewed data.
@MainActor
enum ChineseSentenceTrainService {

    struct Sentence: Sendable {
        let theme: String
        let hanzi: String
        let gloss: String
        let order: Int
    }

    static let sharedByTheme: [String: [Sentence]] = load()

    static func train(theme: String?, seedText: String, limit: Int = 5, offset: Int = 0) async -> [ChineseTrainLink] {
        let pool = orderedPool(for: theme)
        guard !pool.isEmpty else { return [] }

        let target = min(max(limit, 2), 12)

        // Target-word drill: a short seed (e.g. 是, 个, 卡车 typed alone in
        // Area A) walks every sentence containing that word first, so the
        // learner meets the same word in different environments. Greedy
        // shared-word chaining continues afterwards if room remains.
        let seedHanzi = ChineseTrainText.compactHanzi(seedText)
        let targetWord: String? = (seedHanzi.count >= 1 && seedHanzi.count <= 4) ? seedHanzi : nil
        let targetMatches: [Int] = targetWord.map { word in
            pool.indices.filter { pool[$0].hanzi.contains(word) }
        } ?? []

        var path: [Int] = []
        var used: Set<Int> = []

        if targetMatches.count >= 2 {
            let shift = ((offset % targetMatches.count) + targetMatches.count) % targetMatches.count
            let rotated = Array(targetMatches[shift...]) + Array(targetMatches[..<shift])
            path = Array(rotated.prefix(target))
            used = Set(path)
        } else {
            let seed = seedIndex(in: pool, seedText: seedText, offset: offset)
            path = [seed]
            used = [seed]
        }

        while path.count < target {
            let previous = pool[path[path.count - 1]]
            guard let next = bestNext(after: previous, in: pool, used: used, offset: offset) else { break }
            path.append(next)
            used.insert(next)
        }

        var links: [ChineseTrainLink] = []
        for (position, poolIndex) in path.enumerated() {
            let sentence = pool[poolIndex]
            var bridge: String?
            var bridgePosition: Int?
            var bridgePinyin: String?
            var bridgeGloss: String?

            if position > 0 {
                let previousSentence = pool[path[position - 1]]
                var usedTargetBridge = false

                if let targetWord,
                   previousSentence.hanzi.contains(targetWord),
                   sentence.hanzi.contains(targetWord),
                   let bridgeChar = targetWord.last,
                   let bridgeIndex = previousSentence.hanzi.firstIndex(of: bridgeChar) {
                    let pos = previousSentence.hanzi.distance(from: previousSentence.hanzi.startIndex, to: bridgeIndex)
                    bridge = String(bridgeChar)
                    bridgePosition = pos
                    bridgePinyin = ChineseTrainText.syllable(
                        in: previousSentence.hanzi,
                        pinyin: ChineseDriftService.displayPinyin(previousSentence.hanzi.pinyin),
                        at: pos
                    )
                    bridgeGloss = await ChineseDriftService.shared.characterGloss(
                        for: bridgeChar,
                        pinyin: bridgePinyin
                    )
                    usedTargetBridge = true
                }

                if !usedTargetBridge, let shared = sharedBridge(from: previousSentence, to: sentence) {
                    bridge = String(shared.character)
                    bridgePosition = shared.position
                    bridgePinyin = shared.pinyin
                    bridgeGloss = await ChineseDriftService.shared.characterGloss(
                        for: shared.character,
                        pinyin: shared.pinyin
                    )
                }
            }

            links.append(
                ChineseTrainLink(
                    source: .sentences,
                    word: sentence.hanzi,
                    pinyin: ChineseDriftService.displayPinyin(sentence.hanzi.pinyin),
                    gloss: sentence.gloss,
                    bridge: bridge,
                    bridgePosition: bridgePosition,
                    bridgePinyin: bridgePinyin,
                    bridgeGloss: bridgeGloss
                )
            )
        }
        return links
    }

    // MARK: - Pool

    private static func orderedPool(for theme: String?) -> [Sentence] {
        if let theme {
            return sharedByTheme[theme] ?? []
        }
        var result: [Sentence] = []
        for name in TrainThemes.order {
            result.append(contentsOf: sharedByTheme[name] ?? [])
        }
        for name in sharedByTheme.keys.sorted() where !TrainThemes.order.contains(name) {
            result.append(contentsOf: sharedByTheme[name] ?? [])
        }
        return result
    }

    private static func load() -> [String: [Sentence]] {
        var result: [String: [Sentence]] = [:]
        var order = 0

        func absorb(_ contents: String) {
            for line in contents.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
                let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard fields.count >= 3 else { continue }
                let theme = fields[0].trimmingCharacters(in: .whitespaces)
                let hanzi = fields[1].trimmingCharacters(in: .whitespaces)
                let gloss = fields[2].trimmingCharacters(in: .whitespaces)
                guard !theme.isEmpty, !hanzi.isEmpty else { continue }
                result[theme, default: []].append(
                    Sentence(theme: theme, hanzi: hanzi, gloss: gloss, order: order)
                )
                order += 1
            }
        }

        if let url = Bundle.main.url(forResource: "TrainThemeSentences", withExtension: "txt"),
           let contents = try? String(contentsOf: url, encoding: .utf8) {
            absorb(contents)
        }

        let supportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        if let overrideURL = supportDir?.appendingPathComponent("HjarnaTalk/train-theme-sentences.txt"),
           let contents = try? String(contentsOf: overrideURL, encoding: .utf8) {
            absorb(contents)
        }

        return result
    }

    // MARK: - Seed and routing

    private static func seedIndex(in pool: [Sentence], seedText: String, offset: Int) -> Int {
        let seedHanzi = ChineseTrainText.compactHanzi(seedText)
        guard !seedHanzi.isEmpty else {
            return ((offset % pool.count) + pool.count) % pool.count
        }

        if let exact = pool.firstIndex(where: { $0.hanzi.contains(seedHanzi) }) {
            return exact
        }

        let seedCharacters = Set(seedHanzi.filter { ChineseTrainText.isContent($0) })
        guard !seedCharacters.isEmpty else {
            return ((offset % pool.count) + pool.count) % pool.count
        }

        let scored = pool.enumerated().map { index, sentence in
            (
                index: index,
                overlap: Set(sentence.hanzi.filter { ChineseTrainText.isContent($0) }).intersection(seedCharacters).count
            )
        }.filter { $0.overlap > 0 }
            .sorted {
                if $0.overlap != $1.overlap { return $0.overlap > $1.overlap }
                return pool[$0.index].hanzi.count < pool[$1.index].hanzi.count
            }

        guard let top = scored.first else {
            return ((offset % pool.count) + pool.count) % pool.count
        }
        let ties = scored.filter { $0.overlap == top.overlap }.map(\.index)
        return ties[offset % ties.count]
    }

    private static func bestNext(after previous: Sentence, in pool: [Sentence], used: Set<Int>, offset: Int) -> Int? {
        struct Scored {
            let index: Int
            let sameTheme: Bool
            let commonLength: Int
            let sharedCount: Int
        }

        let previousContent = Set(previous.hanzi.filter { ChineseTrainText.isContent($0) })
        var scored: [Scored] = []

        for (index, candidate) in pool.enumerated() where !used.contains(index) {
            let shared = previousContent.intersection(
                Set(candidate.hanzi.filter { ChineseTrainText.isContent($0) })
            ).count
            guard shared > 0 else { continue }
            scored.append(
                Scored(
                    index: index,
                    sameTheme: candidate.theme == previous.theme,
                    commonLength: longestCommonContentSubstring(previous.hanzi, candidate.hanzi).count,
                    sharedCount: shared
                )
            )
        }

        guard !scored.isEmpty else { return nil }
        scored.sort {
            if $0.sameTheme != $1.sameTheme { return $0.sameTheme && !$1.sameTheme }
            if $0.commonLength != $1.commonLength { return $0.commonLength > $1.commonLength }
            if $0.sharedCount != $1.sharedCount { return $0.sharedCount > $1.sharedCount }
            if pool[$0.index].hanzi.count != pool[$1.index].hanzi.count {
                return pool[$0.index].hanzi.count < pool[$1.index].hanzi.count
            }
            return pool[$0.index].order < pool[$1.index].order
        }

        guard let top = scored.first else { return nil }
        let ties = scored.filter {
            $0.sameTheme == top.sameTheme && $0.commonLength == top.commonLength && $0.sharedCount == top.sharedCount
        }.map(\.index)
        return offset > 0 ? ties[offset % ties.count] : ties[0]
    }

    private static func sharedBridge(from previous: Sentence, to current: Sentence) -> (character: Character, position: Int, pinyin: String?)? {
        let substring = longestCommonContentSubstring(previous.hanzi, current.hanzi)
        let chosen: Character
        let position: Int

        if substring.count >= 2, let first = substring.first, let idx = previous.hanzi.firstIndex(of: first) {
            chosen = first
            position = previous.hanzi.distance(from: previous.hanzi.startIndex, to: idx)
        } else {
            guard let entry = ChineseTrainText.contentPositions(in: previous.hanzi).first(where: {
                current.hanzi.contains($0.character)
            }) else { return nil }
            chosen = entry.character
            position = entry.position
        }

        let reading = ChineseTrainText.syllable(
            in: previous.hanzi,
            pinyin: ChineseDriftService.displayPinyin(previous.hanzi.pinyin),
            at: position
        )
        return (chosen, position, reading)
    }

    private static func longestCommonContentSubstring(_ lhs: String, _ rhs: String) -> String {
        let left = Array(lhs)
        let right = Array(rhs)
        guard !left.isEmpty, !right.isEmpty else { return "" }

        for length in stride(from: min(left.count, right.count), through: 2, by: -1) {
            for start in 0...(left.count - length) {
                let window = Array(left[start..<(start + length)])
                guard window.allSatisfy({ ChineseTrainText.isContent($0) }) else { continue }
                let needle = String(window)
                if rhs.contains(needle) {
                    return needle
                }
            }
        }
        return ""
    }
}
