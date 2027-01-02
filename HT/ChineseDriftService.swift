import Foundation

struct ChineseDriftSuggestion: Identifiable, Sendable {
    let word: String
    let pinyin: String
    let definition: String
    let example: String?

    var id: String { "\(word)|\(pinyin)|\(definition)" }
}

struct ChineseDriftGroup: Identifiable, Sendable {
    let title: String
    let suggestions: [ChineseDriftSuggestion]

    var id: String { title }
}

@MainActor
final class ChineseDriftService {
    static let shared = ChineseDriftService()

    private struct Entry: Sendable {
        let traditional: String
        let simplified: String
        let pinyin: String
        let definition: String
    }

    private var entries: [Entry]?
    private var loadingTask: Task<[Entry], Never>?

    // A few useful examples make the first exploration immediately usable.
    // Other dictionary matches remain available as individual words.
    private static let examples: [String: String] = [
        "机会": "这是一个好机会。",
        "开会": "我们下午开会。",
        "会议": "会议马上开始。",
        "学会": "我学会了做饭。",
        "智慧": "她很有智慧。",
        "意见": "我想听听你的意见。",
        "思考": "我需要时间思考。",
        "不好意思": "不好意思，我来晚了。",
        "有意思": "这个故事很有意思。",
        "没意思": "这个电影没意思。",
        "什么意思": "你这句话是什么意思？"
    ]

    private static let preferredWords: [String: [String]] = [
        "会": ["不会", "机会", "开会", "会议", "学会", "社会", "会话", "会员", "会面", "协会"],
        "意": ["意思", "意见", "注意", "满意", "意外", "同意", "意义", "故意", "心意"],
        "思": ["意思", "思考", "思想", "思念", "思维", "相思"],
        "意思": ["有意思", "没意思", "什么意思", "不好意思"]
    ]

    private init() {}

    func groups(for anchor: String, pinyin: String?) async -> [ChineseDriftGroup] {
        let entries = await loadEntries()
        guard !entries.isEmpty else { return [] }

        // Older saved phrases can still contain Arabic digits. Convert them to
        // Hanzi here as well so Explorer works for those anchors without
        // requiring the phrase to be re-analysed in Area C first.
        let convertedAnchor = anchor.convertingDigitsToHanzi
        let hanzi = String(convertedAnchor.filter(Self.isHanzi))
        guard !hanzi.isEmpty else { return [] }

        var groups: [ChineseDriftGroup] = []
        let chunkMatches = entriesContaining(hanzi, in: entries)
        let chunkTitle = hanzi.count > 1 ? "Words containing \(hanzi)" : "Words with \(hanzi)"
        let chunkSuggestions = suggestions(from: chunkMatches, anchor: hanzi)
        if !chunkSuggestions.isEmpty {
            groups.append(ChineseDriftGroup(title: chunkTitle, suggestions: chunkSuggestions))
        }

        if hanzi.count > 1 {
            for character in hanzi where String(character) != hanzi {
                let key = String(character)
                let matches = entriesContaining(key, in: entries)
                let suggestions = suggestions(from: matches, anchor: key)
                if !suggestions.isEmpty {
                    groups.append(ChineseDriftGroup(title: "Words with \(key)", suggestions: suggestions))
                }
            }
        }

        // A digit anchor arrives with a digit "pinyin" such as "49"; ignore it
        // and derive pronunciation from the converted Hanzi instead.
        let providedPinyin = pinyin ?? ""
        let targetPinyin = providedPinyin.contains(where: { $0.isLetter }) ? providedPinyin : hanzi.pinyin
        let baseKey = Self.pinyinBase(targetPinyin)
        let toneKey = Self.pinyinToneKey(targetPinyin)
        if !baseKey.isEmpty {
            let soundMatches = entries.filter {
                $0.simplified.count == hanzi.count &&
                Self.pinyinBase($0.pinyin) == baseKey &&
                $0.simplified != hanzi && $0.traditional != hanzi
            }

            let exactTone = soundMatches.filter { Self.pinyinToneKey($0.pinyin) == toneKey }
            let similarTone = soundMatches.filter { Self.pinyinToneKey($0.pinyin) != toneKey }
            let exactSuggestions = suggestions(from: exactTone, anchor: "")
            let similarSuggestions = suggestions(from: similarTone, anchor: "")
            if !exactSuggestions.isEmpty {
                groups.append(ChineseDriftGroup(title: "Same pronunciation", suggestions: exactSuggestions))
            }
            if !similarSuggestions.isEmpty {
                groups.append(ChineseDriftGroup(title: "Same syllable, different tone", suggestions: similarSuggestions))
            }
        }

        if hanzi.count == 1,
           let radicalNumber = HanCharacterFactService.radicalNumber(for: hanzi) {
            let radicalChars = Set(HanCharacterFactService.characters(withRadicalNumber: radicalNumber))
            let matches = entries.filter {
                $0.simplified.count == 1 &&
                radicalChars.contains($0.simplified) &&
                $0.simplified != hanzi &&
                $0.traditional != hanzi
            }
            let sameRadical = suggestions(from: matches, anchor: "")
            if !sameRadical.isEmpty {
                groups.append(ChineseDriftGroup(title: "Same radical", suggestions: sameRadical))
            }
        }

        return groups
    }

    private func entriesContaining(_ anchor: String, in entries: [Entry]) -> [Entry] {
        entries.filter { entry in
            entry.simplified != anchor && entry.traditional != anchor &&
            (entry.simplified.contains(anchor) || entry.traditional.contains(anchor))
        }
    }

    private func loadEntries() async -> [Entry] {
        if let entries { return entries }
        if let loadingTask { return await loadingTask.value }

        let task = Task.detached(priority: .userInitiated) {
            Self.readDictionary()
        }
        loadingTask = task
        let loaded = await task.value
        entries = loaded
        loadingTask = nil
        return loaded
    }

    nonisolated private static func readDictionary() -> [Entry] {
        guard let url = Bundle.main.url(forResource: "CC-CEDICT", withExtension: "txt"),
              let contents = try? String(contentsOf: url, encoding: .utf8) else {
            return []
        }

        return contents.split(whereSeparator: \.isNewline).compactMap { line in
            guard !line.hasPrefix("#"),
                  let openBracket = line.firstIndex(of: "["),
                  let closeBracket = line[openBracket...].firstIndex(of: "]") else { return nil }

            let forms = line[..<openBracket].split(separator: " ")
            guard forms.count >= 2 else { return nil }

            let rawPinyin = String(line[line.index(after: openBracket)..<closeBracket])
            let remainder = line[line.index(after: closeBracket)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let senses = remainder
                .split(separator: "/", omittingEmptySubsequences: true)
                .prefix(3)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let definitions = senses.joined(separator: "; ")
            guard !definitions.isEmpty else { return nil }

            return Entry(
                traditional: String(forms[0]),
                simplified: String(forms[1]),
                pinyin: rawPinyin,
                definition: definitions
            )
        }
    }

    /// base syllable → tone key → characters with that reading, built once
    /// from single-character CC-CEDICT entries for Phrase Vault sound search.
    private var soundIndex: [String: [String: Set<String>]]?

    private func buildSoundIndex(from entries: [Entry]) -> [String: [String: Set<String>]] {
        var index: [String: [String: Set<String>]] = [:]
        for entry in entries where entry.simplified.count == 1 && entry.traditional.count == 1 {
            let base = Self.pinyinBase(entry.pinyin)
            guard !base.isEmpty else { continue }
            let tone = Self.pinyinToneKey(entry.pinyin)
            index[base, default: [:]][tone, default: []].insert(entry.simplified)
            index[base, default: [:]][tone, default: []].insert(entry.traditional)
        }
        return index
    }

    /// All characters sharing `character`'s reading — the expansion behind
    /// Phrase Vault's Sound search. `sameTone: true` returns true
    /// homophones only (是 → 事 世 市 室); `false` also includes other
    /// tones of the same syllable (十 shí 时 识). The query character is
    /// always included so a phrase containing it still matches.
    func homophones(of character: String, sameTone: Bool) async -> Set<String> {
        guard let target = character.first, Self.isHanzi(target) else { return [] }
        let query = String(target)
        var result: Set<String> = [query]

        let entries = await loadEntries()
        guard !entries.isEmpty else { return result }
        if soundIndex == nil { soundIndex = buildSoundIndex(from: entries) }

        let reading = query.pinyin
        let base = Self.pinyinBase(reading)
        guard !base.isEmpty, let byTone = soundIndex?[base] else { return result }
        if sameTone {
            result.formUnion(byTone[Self.pinyinToneKey(reading)] ?? [])
        } else {
            for (_, characters) in byTone { result.formUnion(characters) }
        }
        return result
    }

    private func suggestions(from matches: [Entry], anchor: String) -> [ChineseDriftSuggestion] {
        var seen = Set<String>()
        let preferred = Self.preferredWords[anchor] ?? []
        let preferredRanks = Dictionary(uniqueKeysWithValues: preferred.enumerated().map { ($1, $0) })
        let sorted = matches.sorted { lhs, rhs in
            let leftRank = preferredRanks[lhs.simplified] ?? Int.max
            let rightRank = preferredRanks[rhs.simplified] ?? Int.max
            if leftRank != rightRank { return leftRank < rightRank }
            if lhs.simplified.count != rhs.simplified.count {
                return lhs.simplified.count < rhs.simplified.count
            }
            return lhs.simplified < rhs.simplified
        }

        return sorted.compactMap { entry in
            guard seen.insert(entry.simplified).inserted else { return nil }
            // Single characters outside the common CJK block (rare variants
            // like 䵹, 〸, 䂖) have no pronunciation in macOS zh voices: they
            // render as pure silence. They also sort first by codepoint, so
            // without this filter they crowd out the useful entries.
            if entry.simplified.count == 1, !Self.isCommonBlockCharacter(entry.simplified) {
                return nil
            }
            return ChineseDriftSuggestion(
                word: entry.simplified,
                pinyin: Self.displayPinyin(entry.pinyin),
                definition: entry.definition,
                example: Self.examples[entry.simplified]
            )
        }.prefix(10).map { $0 }
    }

    private static func isCommonBlockCharacter(_ word: String) -> Bool {
        word.unicodeScalars.allSatisfy { (0x4E00...0x9FFF).contains($0.value) }
    }

    nonisolated static func isHanzi(_ character: Character) -> Bool {
        character.unicodeScalars.contains {
            (0x3400...0x4DBF).contains($0.value) ||
            (0x4E00...0x9FFF).contains($0.value) ||
            (0x20000...0x2A6DF).contains($0.value)
        }
    }

    private nonisolated static func pinyinParts(_ raw: String) -> [String] {
        raw.lowercased()
            .replacingOccurrences(of: "u:", with: "ü")
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
    }

    private nonisolated static func pinyinBase(_ raw: String) -> String {
        pinyinParts(raw).map { syllable in
            let noToneNumber = syllable.replacingOccurrences(of: #"[0-5]$"#, with: "", options: .regularExpression)
            return noToneNumber.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        }.joined()
    }

    private nonisolated static func pinyinToneKey(_ raw: String) -> String {
        pinyinParts(raw).map { syllable in
            if let last = syllable.last, let tone = last.wholeNumberValue, (0...5).contains(tone) {
                return String(syllable.dropLast()) + String(tone)
            }
            let decomposed = syllable.decomposedStringWithCanonicalMapping
            var tone = 5
            for scalar in decomposed.unicodeScalars {
                switch scalar.value {
                case 0x0304: tone = 1 // macron
                case 0x0301: tone = 2 // acute
                case 0x030C: tone = 3 // caron
                case 0x0300: tone = 4 // grave
                default: break
                }
            }
            let base = syllable.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            return base + String(tone)
        }.joined(separator: " ")
    }

    nonisolated static func displayPinyin(_ raw: String) -> String {
        pinyinParts(raw).map { rawSyllable in
            guard let last = rawSyllable.last, let tone = last.wholeNumberValue, (0...5).contains(tone) else {
                return rawSyllable.replacingOccurrences(of: "v", with: "ü")
            }

            var syllable = String(rawSyllable.dropLast()).replacingOccurrences(of: "v", with: "ü")
            guard (1...4).contains(tone) else { return syllable }
            let lower = syllable.lowercased()
            let target: Character?
            if lower.contains("a") {
                target = "a"
            } else if lower.contains("e") {
                target = "e"
            } else if lower.contains("ou") {
                target = "o"
            } else if lower.hasSuffix("iu") {
                target = "u"
            } else if lower.hasSuffix("ui") {
                target = "i"
            } else {
                target = syllable.reversed().first(where: { "aeiouü".contains($0) })
            }

            guard let target,
                  let index = syllable.firstIndex(where: { $0.lowercased() == String(target) }) else { return syllable }
            let original = syllable[index]
            let marks: [Character: [String]] = [
                "a": ["ā", "á", "ǎ", "à"], "e": ["ē", "é", "ě", "è"],
                "i": ["ī", "í", "ǐ", "ì"], "o": ["ō", "ó", "ǒ", "ò"],
                "u": ["ū", "ú", "ǔ", "ù"], "ü": ["ǖ", "ǘ", "ǚ", "ǜ"]
            ]
            let options = marks[Character(String(target).lowercased())] ?? []
            guard options.indices.contains(tone - 1) else { return syllable }
            var marked = Character(options[tone - 1])
            if original.isUppercase { marked = Character(String(marked).uppercased()) }
            syllable.replaceSubrange(index...index, with: String(marked))
            return syllable
        }.joined(separator: " ")
    }

    // MARK: - Character train

    private struct TrainCandidate {
        let word: String
        let continuable: Bool
        let themeMatch: Bool
        let length: Int
        let hskLevel: Int
        let rarity: Int

        var lengthBucket: Int {
            length == 2 ? 0 : (length == 3 ? 1 : 2)
        }

        /// Lower is better. A word that can hand the chain on comes first;
        /// then theme matches (when a theme is selected), short compounds,
        /// HSK level, then how common its characters are in the dictionary.
        var sortKey: (Int, Int, Int, Int, Int, String) {
            (continuable ? 0 : 1, themeMatch ? 0 : 1, lengthBucket, hskLevel, -rarity, word)
        }

        var rerollKey: (Int, Int, Int, Int) {
            (continuable ? 0 : 1, themeMatch ? 0 : 1, lengthBucket, hskLevel)
        }
    }

    private var trainCharacterIndex: [Character: [Int]]?
    private var trainWordEntries: [String: [Entry]]?
    private var trainHSKCompounds: [Character: Int]?
    private var trainCharacterPopularity: [Character: Int]?

    private static let trainRejectedDefinitionPrefixes = [
        "surname ", "variant of", "old variant", "archaic variant", "used in",
        "see ", "abbr. for", "japanese variant", "korean variant",
        "given name", "place name", "old name"
    ]

    /// Builds a chain of real CC-CEDICT words. The seed is the current phrase;
    /// every following card is a compound containing the character the
    /// previous card hands on, and introduces a new character to walk from.
    /// No AI and no hand-written chains: the same seed and offset always
    /// produce the same train.
    func train(from text: String, limit: Int = 5, offset: Int = 0, theme: String? = nil) async -> [ChineseTrainLink] {
        let entries = await loadEntries()
        guard !entries.isEmpty else { return [] }

        let words = trainWordEntries ?? makeTrainWordEntries(from: entries)
        let index = trainCharacterIndex ?? makeTrainCharacterIndex(from: entries)
        let popularity = trainCharacterPopularity ?? index.mapValues(\.count)
        let hsk = HSKVocabulary.shared
        let compounds = trainHSKCompounds ?? makeTrainHSKCompounds(from: hsk)

        trainWordEntries = words
        trainCharacterIndex = index
        trainCharacterPopularity = popularity
        trainHSKCompounds = compounds

        let themeWords = TrainThemes.words(for: theme)

        guard let seed = trainSeed(from: text, words: words),
              let seedEntry = trainGlossEntry(for: seed, words: words) else {
            return []
        }

        let stepCount = min(max(limit, 2), 12)

        func bridge(in word: String, excluding previous: Character?) -> (character: Character, position: Int)? {
            var best: Character?
            var bestScore = (-1, -1)
            var bestPosition = -1

            for (position, character) in word.enumerated() {
                guard trainIsContent(character), character != previous else { continue }
                let score = (compounds[character] ?? 0, popularity[character] ?? 0)
                let isBetter = score.0 > bestScore.0
                    || (score.0 == bestScore.0 && score.1 > bestScore.1)
                    || (score == bestScore && position > bestPosition)
                if isBetter {
                    best = character
                    bestScore = score
                    bestPosition = position
                }
            }
            guard let best else { return nil }
            return (best, bestPosition)
        }

        func candidates(for bridge: Character, used: Set<String>) -> [TrainCandidate] {
            var byWord: [String: TrainCandidate] = [:]

            for entryIndex in index[bridge] ?? [] {
                let entry = entries[entryIndex]
                let word = entry.simplified
                guard word.count >= 2,
                      word.count <= 4,
                      word.contains(bridge),
                      !used.contains(word) else { continue }

                let others = word.filter { $0 != bridge }
                let continuable = others.contains(where: trainIsContent)
                let level = hsk[word]?.level ?? 99
                let rarity = word.map { popularity[$0] ?? 0 }.min() ?? 0
                let candidate = TrainCandidate(
                    word: word,
                    continuable: continuable,
                    themeMatch: themeWords.contains(word),
                    length: word.count,
                    hskLevel: level,
                    rarity: rarity
                )

                if let existing = byWord[word] {
                    if candidate.sortKey < existing.sortKey {
                        byWord[word] = candidate
                    }
                } else {
                    byWord[word] = candidate
                }
            }

            return byWord.values.sorted { $0.sortKey < $1.sortKey }
        }

        var links: [ChineseTrainLink] = [
            ChineseTrainLink(
                word: seed,
                pinyin: Self.displayPinyin(seedEntry.pinyin),
                gloss: trainGloss(for: seed, fallback: seedEntry.definition),
                bridge: nil,
                bridgePinyin: nil,
                bridgeGloss: nil
            )
        ]

        var used: Set<String> = [seed]
        var previousWord = seed
        var previousEntry = seedEntry
        var nextBridge = bridge(in: seed, excluding: nil)

        while links.count < stepCount, let shared = nextBridge {
            let pool = candidates(for: shared.character, used: used)
            guard let top = pool.first else { break }

            let rerollPool = pool.filter { $0.rerollKey == top.rerollKey }
            let picked = offset > 0
                ? rerollPool[offset % rerollPool.count]
                : top

            guard let entry = trainGlossEntry(for: picked.word, words: words) else { break }

            // The arrow describes the shared character as it is read in the
            // previous word: 更 in 更新 is gēng "to renew", not gèng "more".
            let reading = ChineseTrainText.syllable(
                in: previousWord,
                pinyin: Self.displayPinyin(previousEntry.pinyin),
                at: shared.position
            )
            let sharedEntry = trainCharacterEntry(
                for: shared.character,
                reading: reading,
                words: words
            )

            links.append(
                ChineseTrainLink(
                    word: picked.word,
                    pinyin: Self.displayPinyin(entry.pinyin),
                    gloss: trainGloss(for: picked.word, fallback: entry.definition),
                    bridge: String(shared.character),
                    bridgePosition: shared.position,
                    bridgePinyin: reading ?? sharedEntry.map { Self.displayPinyin($0.pinyin) },
                    bridgeGloss: sharedEntry.map {
                        trainBridgeGloss(
                            for: String(shared.character),
                            reading: reading,
                            fallback: $0.definition
                        )
                    }
                )
            )

            used.insert(picked.word)
            previousWord = picked.word
            previousEntry = entry
            nextBridge = bridge(in: picked.word, excluding: shared.character)
        }

        return links
    }

    private func trainIsContent(_ character: Character) -> Bool {
        ChineseTrainText.isContent(character)
    }

    /// The arrow gloss for a character handed on by a vault phrase. The
    /// phrase's own pinyin supplies the reading, so the sense matches the way
    /// the character was actually used.
    func characterGloss(for character: Character, pinyin: String?) async -> String? {
        let entries = await loadEntries()
        guard !entries.isEmpty else { return nil }

        let words = trainWordEntries ?? makeTrainWordEntries(from: entries)
        trainWordEntries = words

        guard let entry = trainCharacterEntry(for: character, reading: pinyin, words: words) else {
            return nil
        }
        return trainBridgeGloss(for: String(character), reading: pinyin, fallback: entry.definition)
    }

    /// CC-CEDICT often has several entries for one character: 更 [geng1]
    /// "to change" and 更 [geng4] "more"; 加 [Jia1] "Canada" and 加 [jia1]
    /// "to add". A reading from the containing word or phrase picks the right
    /// one, and lowercase pinyin wins when the tones tie.
    private func trainCharacterEntry(
        for character: Character,
        reading: String?,
        words: [String: [Entry]]
    ) -> Entry? {
        guard let candidates = words[String(character)], !candidates.isEmpty else {
            return nil
        }

        if let reading, !reading.isEmpty {
            let toneKey = Self.pinyinToneKey(reading)
            let toneMatches = candidates.filter {
                Self.pinyinToneKey($0.pinyin) == toneKey
            }
            if let match = preferredCharacterEntry(toneMatches) {
                return match
            }

            let baseKey = Self.pinyinBase(reading)
            let baseMatches = candidates.filter {
                Self.pinyinBase($0.pinyin) == baseKey
            }
            if let match = preferredCharacterEntry(baseMatches) {
                return match
            }
        }

        return preferredCharacterEntry(candidates)
    }

    private func preferredCharacterEntry(_ candidates: [Entry]) -> Entry? {
        candidates.sorted { lhs, rhs in
            characterEntryRank(lhs) < characterEntryRank(rhs)
        }.first
    }

    private func characterEntryRank(_ entry: Entry) -> (Int, Int, String) {
        let rawPinyin = entry.pinyin.trimmingCharacters(in: .whitespacesAndNewlines)
        let properNoun = rawPinyin.first?.isUppercase == true ? 1 : 0

        let lower = entry.definition.lowercased()
        let rejected = Self.trainRejectedDefinitionPrefixes.contains {
            lower.hasPrefix($0)
        } ? 1 : 0

        return (properNoun, rejected, entry.definition)
    }

    /// Cards have room for a short gloss, not a dictionary entry. HSK's own
    /// learner gloss wins when we have one; CC-CEDICT is trimmed to two
    /// senses, without classifier listings, and capped for the card.
    private func trainGloss(for word: String, fallback definition: String) -> String {
        if let hskGloss = HSKVocabulary.shared[word]?.gloss,
           !hskGloss.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return trainCappedGloss(hskGloss)
        }

        var senses = definition
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("CL:") }
        if senses.count > 2 {
            senses = Array(senses.prefix(2))
        }
        return trainCappedGloss(senses.joined(separator: "; "))
    }

    private func trainCappedGloss(_ gloss: String) -> String {
        var text = gloss.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > 44 {
            text = String(text.prefix(43)) + "…"
        }
        return text
    }

    /// The arrow between cards has room for one short sense, not a gloss list.
    /// HSK carries one taught sense per character, while CC-CEDICT keeps them
    /// apart by reading. When the containing word supplies a reading (少 in
    /// 少年 is shào "young", not shǎo "few"), the HSK gloss only wins if its
    /// pronunciation agrees; otherwise the reading-matched entry is the more
    /// trustworthy source.
    private func trainBridgeGloss(
        for word: String,
        reading: String?,
        fallback definition: String
    ) -> String {
        let source: String
        if let hsk = HSKVocabulary.shared[word],
           !hsk.gloss.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           readingMatches(hskReading: hsk.pinyin, reading: reading) {
            source = hsk.gloss
        } else {
            source = definition
        }

        let firstSense = source
            .split(separator: ";")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty && !$0.hasPrefix("CL:") } ?? ""
        var text = firstSense
        if text.count > 18 {
            text = String(text.prefix(17)) + "…"
        }
        return text
    }

    private func readingMatches(hskReading: String, reading: String?) -> Bool {
        guard let reading, !reading.isEmpty else { return true }
        let hsk = hskReading.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !hsk.isEmpty else { return true }
        return Self.pinyinToneKey(hsk) == Self.pinyinToneKey(reading)
    }

    private func trainEntryIsUsable(_ entry: Entry) -> Bool {
        let word = entry.simplified
        guard !word.isEmpty,
              word.count <= 4,
              word.allSatisfy({ Self.isHanzi($0) }) else {
            return false
        }

        let definition = entry.definition.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !definition.isEmpty else { return false }

        let lower = definition.lowercased()
        if Self.trainRejectedDefinitionPrefixes.contains(where: { lower.hasPrefix($0) }) {
            return false
        }
        if definition.range(of: #"^[A-Z][a-z]+$"#, options: .regularExpression) != nil {
            return false
        }
        return true
    }

    private func makeTrainCharacterIndex(from entries: [Entry]) -> [Character: [Int]] {
        var index: [Character: [Int]] = [:]
        for (position, entry) in entries.enumerated() where trainEntryIsUsable(entry) {
            for character in Set(entry.simplified) {
                index[character, default: []].append(position)
            }
        }
        return index
    }

    private func makeTrainWordEntries(from entries: [Entry]) -> [String: [Entry]] {
        var words: [String: [Entry]] = [:]
        for entry in entries where trainEntryIsUsable(entry) {
            words[entry.simplified, default: []].append(entry)
        }
        return words
    }

    private func makeTrainHSKCompounds(from hsk: [String: HSKVocabulary.Word]) -> [Character: Int] {
        var compounds: [Character: Int] = [:]
        for word in hsk.keys where word.count >= 2 {
            for character in Set(word) {
                compounds[character, default: 0] += 1
            }
        }
        return compounds
    }

    private func trainSeed(from text: String, words: [String: [Entry]]) -> String? {
        // The whole phrase is the best seed when it is itself a dictionary
        // word — 更多, 不好意思, 你好. Otherwise fall back to its last
        // multi-character content word.
        let converted = text.convertingDigitsToHanzi
        let compact = converted.filter { Self.isHanzi($0) }
        if compact.count >= 2, compact.count <= 6, words[compact] != nil {
            return compact
        }

        let tokens = AppleChineseTokenizer.shared.tokenize(converted)
        let content = tokens.filter { token in
            token.contains(where: { Self.isHanzi($0) })
                && token.contains(where: trainIsContent)
        }
        let multiCharacter = content.filter {
            $0.count >= 2 && !$0.allSatisfy { ChineseTrainText.numeralCharacters.contains($0) }
        }

        if let seed = multiCharacter.reversed().first(where: { words[$0] != nil }) {
            return seed
        }
        if let seed = multiCharacter.last {
            return seed
        }
        if let seed = content.reversed().first(where: { words[$0] != nil }) {
            return seed
        }
        return content.last
    }

    /// CC-CEDICT often has several entries for one spelling. HSK's taught
    /// pronunciation tells us which sense to show — 多少 as "how much"
    /// rather than "number; amount".
    private func trainGlossEntry(for word: String, words: [String: [Entry]]) -> Entry? {
        guard let candidates = words[word], !candidates.isEmpty else { return nil }

        if let hsk = HSKVocabulary.shared[word] {
            let target = hsk.pinyin.lowercased()
            if let exact = candidates.first(where: {
                Self.displayPinyin($0.pinyin).lowercased() == target
            }) {
                return exact
            }

            let targetBase = Self.pinyinBase(hsk.pinyin)
            if !targetBase.isEmpty,
               let matching = candidates.first(where: { Self.pinyinBase($0.pinyin) == targetBase }) {
                return matching
            }
        }

        if word.count == 1 {
            return preferredCharacterEntry(candidates) ?? candidates.first
        }

        return candidates.first
    }
}

// MARK: - Local radical / structure layer
//
// This is deliberately a small, bundled table rather than a network lookup.
// It explains visible character structure for anchors HT already shows in the
// Explorer. It is not a dictionary, not a validator for Area C glosses, and it
// never translates anything.

struct ChineseRadicalEntry: Identifiable, Sendable {
    let character: String
    let pinyin: String
    let radical: String
    let radicalName: String
    let radicalMeaning: String
    let components: [String]
    let phonetic: String?
    let note: String?
    let layout: String?
    let variants: [String]

    var id: String { character }
}

enum ChineseRadicalService {
    static func entry(for character: String) -> ChineseRadicalEntry? {
        // User overrides win, then curated wording; generated data only fills gaps.
        StructureOverrideService.entry(for: character)
            ?? table[character]
            ?? HanCharacterFactService.entry(for: character)
    }

    /// Bound (Kangxi-variant) radical forms speak as their real parent
    /// character, not their archaic Unicode fallback reading — e.g.
    /// 灬 speaks 火 (huǒ), 忄 speaks 心 (xīn), 氵 speaks 水 (shuǐ).
    static let boundRadicalSpokenForms: [String: String] = [
        "灬": "火",
        "忄": "心",
        "氵": "水",
        "扌": "手",
        "讠": "言",
        "饣": "食",
        "纟": "丝",
        "钅": "金",
        "艹": "草",
        "辶": "走",
        "阝": "阜",
        "犭": "犬",
        "月": "肉",
        "王": "玉",
    ]

    /// The text TTS should pronounce for a structure glyph: the parent
    /// character for bound radical forms, the glyph itself otherwise.
    static func spokenForm(for glyph: String) -> String {
        boundRadicalSpokenForms[glyph] ?? glyph
    }

    private static func r(
        _ character: String,
        _ pinyin: String,
        _ radical: String,
        _ radicalName: String,
        _ radicalMeaning: String,
        _ components: [String],
        phonetic: String? = nil,
        note: String? = nil,
        layout: String? = nil,
        variants: [String] = []
    ) -> ChineseRadicalEntry {
        ChineseRadicalEntry(
            character: character,
            pinyin: pinyin,
            radical: radical,
            radicalName: radicalName,
            radicalMeaning: radicalMeaning,
            components: components,
            phonetic: phonetic,
            note: note,
            layout: layout,
            variants: variants
        )
    }

    private static let table: [String: ChineseRadicalEntry] = {
        let rows: [ChineseRadicalEntry] = [
            r("一", "yī", "一", "一", "one", ["一"], note: "One; also a radical on its own."),
            r("二", "èr", "一", "一", "one", ["一", "二"], note: "Two."),
            r("三", "sān", "一", "一", "one", ["一", "二", "一"], note: "Three."),
            r("十", "shí", "十", "十", "ten", ["十"], note: "Ten. Different from 石 (stone)."),
            r("上", "shàng", "一", "一", "one", ["丨", "一", "一"], note: "Up / above."),
            r("下", "xià", "一", "一", "one", ["一", "丨", "丶"], note: "Down / below."),
            r("不", "bù", "一", "一", "one", ["一", "丿", "卜"], note: "Not."),
            r("了", "le", "乙", "乙", "second / bent stroke", ["乛", "亅"], note: "Aspect particle; also liǎo = finish."),
            r("我", "wǒ", "戈", "戈", "halberd", ["丿", "扌", "戈"], note: "Originally a hand holding a weapon; now I / me."),
            r("的", "de", "白", "白", "white", ["白", "勺"], phonetic: "勺", note: "Structural particle; 勺 is the sound hint."),
            r("你", "nǐ", "亻", "单人旁", "person", ["亻", "尔"], phonetic: "尔"),
            r("在", "zài", "土", "土", "earth", ["一", "丿", "土"], note: "At / in."),
            r("是", "shì", "日", "日", "sun", ["日", "疋"], note: "Links subject and predicate. Not the English word yes."),
            r("天", "tiān", "大", "大", "big", ["一", "大"], note: "Sky / day."),
            r("么", "me", "丿", "撇", "slash", ["丿", "厶"]),
            r("中", "zhōng", "丨", "竖", "vertical", ["口", "丨"], note: "Middle; the line passes through 口."),
            r("说", "shuō", "讠", "言字旁", "speech", ["讠", "兑"], phonetic: "兑"),
            r("文", "wén", "文", "文", "writing", ["文"], note: "Writing / language. Also the sound hint in 玫."),
            r("吗", "ma", "口", "口字旁", "mouth", ["口", "马"], phonetic: "马"),
            r("这", "zhè", "辶", "走之底", "walking", ["文", "辶"], phonetic: "文"),
            r("哪", "nǎ", "口", "口字旁", "mouth", ["口", "那"], phonetic: "那"),
            r("好", "hǎo", "女", "女字旁", "woman / kneeling woman", ["女", "子"], note: "Old pictograph woman + child; now simply good."),
            r("有", "yǒu", "月", "月", "moon / flesh", ["𠂇", "月"], note: "Have; the 月 shape comes from an old hand + meat form."),
            r("什", "shén", "亻", "单人旁", "person", ["亻", "十"], phonetic: "十"),
            r("看", "kàn", "目", "目", "eye", ["手", "目"], note: "Hand over eye = look."),
            r("里", "lǐ", "里", "里", "village / inside", ["田", "土"]),
            r("个", "gè", "人", "人", "person", ["人", "丨"]),
            r("会", "huì", "人", "人", "person", ["人", "云"], note: "Meet / know."),
            r("他", "tā", "亻", "单人旁", "person", ["亻", "也"], phonetic: "也"),
            r("很", "hěn", "彳", "双人旁", "step", ["彳", "艮"], phonetic: "艮"),
            r("那", "nà", "阝", "右耳旁", "town", ["冄", "阝"], note: "That; right-side 阝 comes from 邑 (town)."),
            r("意", "yì", "心", "心", "heart", ["立", "日", "心"], note: "Meaning / idea; heart at the bottom."),
            r("学", "xué", "子", "子", "child", ["丶", "冖", "子"], note: "Study / learn."),
            r("明", "míng", "日", "日", "sun", ["日", "月"], note: "Sun + moon = bright / clear."),
            r("为", "wèi", "丶", "点", "dot", ["丶", "丿", "力"], note: "For / do. Used in 认为 (consider)."),
            r("可", "kě", "口", "口字旁", "mouth", ["丁", "口"]),
            r("以", "yǐ", "人", "人", "person", ["厶", "人"], note: "By / with."),
            r("怎", "zěn", "心", "心", "heart", ["乍", "心"], phonetic: "乍"),
            r("得", "de", "彳", "双人旁", "step", ["彳", "日", "一", "寸"], note: "Get / obtain. Used in 觉得 (feel / think)."),
            r("觉", "jué", "见", "见", "see", ["觉"], note: "Feel / realize; also jiào = sleep."),
            r("现", "xiàn", "王", "玉字旁", "jade", ["王", "见"], phonetic: "见"),
            r("没", "méi", "氵", "三点水", "water", ["氵", "殳"], note: "Not have / didn't; also mò = sink."),
            r("来", "lái", "一", "一", "one", ["一", "丷", "木"], note: "Come."),
            r("早", "zǎo", "日", "日", "sun", ["日", "十"], note: "Morning / early."),
            r("吧", "ba", "口", "口字旁", "mouth", ["口", "巴"], phonetic: "巴"),
            r("人", "rén", "人", "人", "person", ["人"]),
            r("第", "dì", "竹", "竹字头", "bamboo", ["⺮", "弟"], phonetic: "弟"),
            r("弟", "dì", "弓", "弓", "bow", ["丷", "弓", "丨"], note: "Younger brother."),
            r("开", "kāi", "廾", "廾", "two hands", ["一", "廾"], note: "Open."),
            r("张", "zhāng", "弓", "弓", "bow", ["弓", "长"], phonetic: "长"),
            r("影", "yǐng", "彡", "三撇", "hair / shadow", ["景", "彡"], phonetic: "景"),
            r("待", "dài", "彳", "双人旁", "step", ["彳", "寺"], phonetic: "寺"),
            r("常", "cháng", "巾", "巾", "cloth", ["⺌", "冖", "巾"]),
            r("帮", "bāng", "巾", "巾", "cloth", ["邦", "巾"], phonetic: "邦"),
            r("块", "kuài", "土", "土", "earth", ["土", "夬"], phonetic: "夬"),
            r("岁", "suì", "山", "山", "mountain", ["山", "夕"], note: "Year."),
            r("心", "xīn", "心", "心", "heart", ["心"]),
            r("想", "xiǎng", "心", "心", "heart", ["相", "心"], phonetic: "相"),
            r("思", "sī", "心", "心", "heart", ["田", "心"], note: "Think."),
            r("情", "qíng", "忄", "竖心旁", "heart", ["忄", "青"], phonetic: "青"),
            r("怕", "pà", "忄", "竖心旁", "heart", ["忄", "白"], phonetic: "白"),
            r("快", "kuài", "忄", "竖心旁", "heart", ["忄", "夬"], phonetic: "夬"),
            r("慢", "màn", "忄", "竖心旁", "heart", ["忄", "曼"], phonetic: "曼"),
            r("忘", "wàng", "心", "心", "heart", ["亡", "心"], phonetic: "亡"),
            r("您", "nín", "心", "心", "heart", ["你", "心"], note: "Polite you."),
            r("手", "shǒu", "手", "手", "hand", ["手"]),
            r("打", "dǎ", "扌", "提手旁", "hand", ["扌", "丁"], phonetic: "丁"),
            r("找", "zhǎo", "扌", "提手旁", "hand", ["扌", "戈"]),
            r("把", "bǎ", "扌", "提手旁", "hand", ["扌", "巴"], phonetic: "巴"),
            r("拿", "ná", "手", "手", "hand", ["合", "手"], note: "Hold / take."),
            r("放", "fàng", "攵", "反文旁", "whip / action", ["方", "攵"], phonetic: "方"),
            r("教", "jiào", "攵", "反文旁", "whip / action", ["孝", "攵"], note: "Teach; also jiāo = teach someone."),
            r("吃", "chī", "口", "口字旁", "mouth", ["口", "乞"], phonetic: "乞"),
            r("味", "wèi", "口", "口字旁", "mouth", ["口", "未"], phonetic: "未"),
            r("和", "hé", "禾", "禾", "grain", ["禾", "口"], note: "And / peaceful."),
            r("告", "gào", "口", "口", "mouth", ["牛", "口"], note: "Tell."),
            r("名", "míng", "口", "口", "mouth", ["夕", "口"], note: "Name."),
            r("咖", "kā", "口", "口字旁", "mouth", ["口", "加"], phonetic: "加"),
            r("啡", "fēi", "口", "口字旁", "mouth", ["口", "非"], phonetic: "非"),
            r("喝", "hē", "口", "口字旁", "mouth", ["口", "曷"], phonetic: "曷"),
            r("喜", "xǐ", "口", "口", "mouth", ["壴", "口"], note: "Joy; drum shape over mouth."),
            r("欢", "huān", "欠", "欠", "yawn / breath", ["又", "欠"], note: "Joy."),
            r("醒", "xǐng", "酉", "酉", "wine vessel", ["酉", "星"], phonetic: "星"),
            r("盐", "yán", "皿", "皿", "dish", ["土", "卜", "皿"], note: "Salt; 皿 is the vessel."),
            r("晚", "wǎn", "日", "日", "sun", ["日", "免"], phonetic: "免"),
            r("晨", "chén", "日", "日", "sun", ["日", "辰"], phonetic: "辰"),
            r("昨", "zuó", "日", "日", "sun", ["日", "乍"], phonetic: "乍"),
            r("时", "shí", "日", "日", "sun", ["日", "寸"]),
            r("星", "xīng", "日", "日", "sun", ["日", "生"], phonetic: "生"),
            r("普", "pǔ", "日", "日", "sun", ["业", "日"], note: "Universal / widespread."),
            r("更", "gèng", "曰", "曰", "say", ["一", "曰", "乂"]),
            r("朋", "péng", "月", "月", "moon", ["月", "月"], note: "Two moons = friend."),
            r("服", "fú", "月", "月", "flesh / clothing", ["月", "及"], note: "Clothing / serve."),
            r("望", "wàng", "月", "月", "moon", ["亡", "月", "王"], note: "Look far into the distance."),
            r("期", "qī", "月", "月", "moon", ["其", "月"], phonetic: "其"),
            r("本", "běn", "木", "木", "tree", ["木", "一"], note: "Root / base; 一 marks the tree base."),
            r("朱", "zhū", "木", "木", "tree", ["木", "一"], note: "Vermilion; marker on the trunk."),
            r("机", "jī", "木", "木字旁", "tree", ["木", "几"], phonetic: "几"),
            r("条", "tiáo", "木", "木", "tree", ["夂", "木"]),
            r("杯", "bēi", "木", "木字旁", "tree", ["木", "不"], phonetic: "不"),
            r("松", "sōng", "木", "木字旁", "tree", ["木", "公"], phonetic: "公"),
            r("林", "lín", "木", "木", "tree", ["木", "木"], note: "Forest."),
            r("果", "guǒ", "木", "木", "tree", ["田", "木"], note: "Fruit on a tree."),
            r("架", "jià", "木", "木", "tree", ["加", "木"], phonetic: "加"),
            r("查", "chá", "木", "木", "tree", ["木", "旦"]),
            r("样", "yàng", "木", "木字旁", "tree", ["木", "羊"], phonetic: "羊"),
            r("核", "hé", "木", "木字旁", "tree", ["木", "亥"], phonetic: "亥"),
            r("格", "gé", "木", "木字旁", "tree", ["木", "各"], phonetic: "各"),
            r("梯", "tī", "木", "木字旁", "tree", ["木", "弟"], phonetic: "弟"),
            r("检", "jiǎn", "木", "木字旁", "tree", ["木", "佥"], phonetic: "佥"),
            r("棒", "bàng", "木", "木字旁", "tree", ["木", "奉"], phonetic: "奉"),
            r("楼", "lóu", "木", "木字旁", "tree", ["木", "娄"], phonetic: "娄"),
            r("正", "zhèng", "止", "止", "stop", ["一", "止"], note: "Straight / correct."),
            r("此", "cǐ", "止", "止", "stop", ["止", "匕"], note: "This."),
            r("步", "bù", "止", "止", "stop", ["止", "少"], note: "Step; two foot-like shapes."),
            r("段", "duàn", "殳", "殳", "old weapon", ["𠉂", "殳"], note: "Section / piece."),
            r("比", "bǐ", "比", "比", "compare", ["比"]),
            r("毫", "háo", "毛", "毛", "hair", ["亠", "毛"]),
            r("气", "qì", "气", "气", "breath", ["气"]),
            r("水", "shuǐ", "水", "水", "water", ["水"]),
            r("汉", "hàn", "氵", "三点水", "water", ["氵", "又"], note: "Han / Chinese."),
            r("汽", "qì", "氵", "三点水", "water", ["氵", "气"], phonetic: "气"),
            r("沉", "chén", "氵", "三点水", "water", ["氵", "冗"]),
            r("沙", "shā", "氵", "三点水", "water", ["氵", "少"], phonetic: "少"),
            r("治", "zhì", "氵", "三点水", "water", ["氵", "台"], phonetic: "台"),
            r("法", "fǎ", "氵", "三点水", "water", ["氵", "去"], note: "Law / method."),
            r("洗", "xǐ", "氵", "三点水", "water", ["氵", "先"], phonetic: "先"),
            r("活", "huó", "氵", "三点水", "water", ["氵", "舌"], phonetic: "舌"),
            r("混", "hùn", "氵", "三点水", "water", ["氵", "昆"], phonetic: "昆"),
            r("清", "qīng", "氵", "三点水", "water", ["氵", "青"], phonetic: "青"),
            r("温", "wēn", "氵", "三点水", "water", ["氵", "昷"], note: "Warm."),
            r("渴", "kě", "氵", "三点水", "water", ["氵", "曷"], phonetic: "曷"),
            r("漂", "piāo", "氵", "三点水", "water", ["氵", "票"], phonetic: "票"),
            r("演", "yǎn", "氵", "三点水", "water", ["氵", "寅"], phonetic: "寅"),
            r("灯", "dēng", "火", "火字旁", "fire", ["火", "丁"], phonetic: "丁"),
            r("炉", "lú", "火", "火字旁", "fire", ["火", "户"], phonetic: "户"),
            r("点", "diǎn", "灬", "四点底", "fire", ["占", "灬"], note: "Dot / point; 灬 is fire at the bottom."),
            r("烤", "kǎo", "火", "火字旁", "fire", ["火", "考"], phonetic: "考"),
            r("烧", "shāo", "火", "火字旁", "fire", ["火", "尧"], phonetic: "尧"),
            r("烫", "tàng", "火", "火", "fire", ["汤", "火"], note: "Hot / scald."),
            r("热", "rè", "灬", "四点底", "fire", ["埶", "灬"]),
            r("然", "rán", "灬", "四点底", "fire", ["肰", "灬"], note: "Originally burn; now also so / however."),
            r("爱", "ài", "心", "心", "heart", ["爫", "冖", "友"], note: "Love; simplified form keeps the old top."),
            r("牛", "niú", "牛", "牛", "cow", ["牛"]),
            r("特", "tè", "牛", "牛字旁", "cow", ["牛", "寺"], phonetic: "寺"),
            r("猫", "māo", "犭", "反犬旁", "dog / animal", ["犭", "苗"], phonetic: "苗"),
            r("球", "qiú", "王", "玉字旁", "jade", ["王", "求"], phonetic: "求"),
            r("理", "lǐ", "王", "玉字旁", "jade", ["王", "里"], phonetic: "里"),
            r("瓶", "píng", "瓦", "瓦", "tile / vessel", ["并", "瓦"], phonetic: "并"),
            r("甜", "tián", "甘", "甘", "sweet", ["舌", "甘"], note: "Tongue + sweet."),
            r("生", "shēng", "生", "生", "life / sprout", ["生"], note: "生 is shēng with -eng, not -an."),
            r("用", "yòng", "用", "用", "use", ["用"]),
            r("电", "diàn", "田", "田", "field", ["田", "乚"]),
            r("男", "nán", "田", "田", "field", ["田", "力"], note: "Field + strength."),
            r("白", "bái", "白", "白", "white", ["白"]),
            r("百", "bǎi", "白", "白", "white", ["一", "白"], note: "Hundred."),
            r("盏", "zhǎn", "皿", "皿", "dish", ["戋", "皿"], phonetic: "戋"),
            r("相", "xiāng", "目", "目", "eye", ["木", "目"], note: "Mutual; tree + eye."),
            r("真", "zhēn", "目", "目", "eye", ["十", "具"], note: "Real."),
            r("眼", "yǎn", "目", "目字旁", "eye", ["目", "艮"], phonetic: "艮"),
            r("着", "zhe", "目", "目", "eye", ["羊", "目"], note: "Aspect particle; also zháo = touch / catch."),
            r("睛", "jīng", "目", "目字旁", "eye", ["目", "青"], phonetic: "青"),
            r("睡", "shuì", "目", "目字旁", "eye", ["目", "垂"], phonetic: "垂"),
            r("知", "zhī", "矢", "矢", "arrow", ["矢", "口"], note: "Know."),
            r("神", "shén", "礻", "示字旁", "altar / spirit", ["礻", "申"], phonetic: "申"),
            r("票", "piào", "示", "示", "altar", ["西", "示"], note: "Ticket."),
            r("种", "zhǒng", "禾", "禾木旁", "grain", ["禾", "中"], phonetic: "中"),
            r("称", "chēng", "禾", "禾木旁", "grain", ["禾", "尔"], phonetic: "尔"),
            r("空", "kōng", "穴", "穴宝盖", "cave", ["穴", "工"], phonetic: "工"),
            r("站", "zhàn", "立", "立", "stand", ["立", "占"], phonetic: "占"),
            r("竞", "jìng", "立", "立", "stand", ["立", "兄"]),
            r("笑", "xiào", "竹", "竹字头", "bamboo", ["⺮", "夭"]),
            r("等", "děng", "竹", "竹字头", "bamboo", ["⺮", "寺"], phonetic: "寺"),
            r("答", "dá", "竹", "竹字头", "bamboo", ["⺮", "合"], phonetic: "合"),
            r("算", "suàn", "竹", "竹字头", "bamboo", ["⺮", "目", "廾"]),
            r("粥", "zhōu", "米", "米", "rice", ["米", "米", "弓"], note: "Congee."),
            r("糕", "gāo", "米", "米字旁", "rice", ["米", "羔"], phonetic: "羔"),
            r("糟", "zāo", "米", "米字旁", "rice", ["米", "曹"], phonetic: "曹"),
            r("系", "xì", "糸", "糸", "silk", ["丿", "糸"], note: "Tie / relation."),
            r("紧", "jǐn", "糸", "绞丝底", "silk", ["坚", "糸"], note: "Tight; silk at the bottom."),
            r("累", "lèi", "糸", "绞丝底", "silk", ["田", "糸"], note: "Tired; silk at the bottom."),
            r("练", "liàn", "纟", "绞丝旁", "silk", ["纟", "东"], note: "Practice."),
            r("红", "hóng", "纟", "绞丝旁", "silk", ["纟", "工"], phonetic: "工"),
            r("绍", "shào", "纟", "绞丝旁", "silk", ["纟", "召"], phonetic: "召"),
            r("经", "jīng", "纟", "绞丝旁", "silk", ["纟", "圣"]),
            r("结", "jié", "纟", "绞丝旁", "silk", ["纟", "吉"], phonetic: "吉"),
            r("给", "gěi", "纟", "绞丝旁", "silk", ["纟", "合"], phonetic: "合"),
            r("统", "tǒng", "纟", "绞丝旁", "silk", ["纟", "充"], phonetic: "充"),
            r("置", "zhì", "罒", "四字头", "net", ["罒", "直"]),
            r("美", "měi", "羊", "羊", "sheep", ["羊", "大"], note: "Beautiful."),
            r("羡", "xiàn", "羊", "羊", "sheep", ["羊", "欠"], note: "Envy."),
            r("老", "lǎo", "老", "老", "old", ["耂", "匕"]),
            r("考", "kǎo", "老", "老", "old", ["耂", "丂"], phonetic: "丂"),
            r("肉", "ròu", "肉", "肉", "meat", ["肉"]),
            r("肌", "jī", "月", "月字旁", "flesh", ["月", "几"], phonetic: "几"),
            r("股", "gǔ", "月", "月字旁", "flesh", ["月", "殳"], phonetic: "殳"),
            r("育", "yù", "月", "月", "flesh", ["亠", "月"], note: "Nurture / education."),
            r("背", "bèi", "月", "月", "flesh", ["北", "月"], phonetic: "北"),
            r("胖", "pàng", "月", "月字旁", "flesh", ["月", "半"], phonetic: "半"),
            r("能", "néng", "月", "月", "flesh", ["厶", "月", "匕", "匕"], note: "Able."),
            r("脆", "cuì", "月", "月字旁", "flesh", ["月", "危"], phonetic: "危"),
            r("脑", "nǎo", "月", "月字旁", "flesh", ["月", "㐫"], note: "Brain; 月 here is body / flesh."),
            r("腹", "fù", "月", "月字旁", "flesh", ["月", "复"], phonetic: "复"),
            r("腿", "tuǐ", "月", "月字旁", "flesh", ["月", "退"], phonetic: "退"),
            r("自", "zì", "自", "自", "self / nose", ["自"]),
            r("色", "sè", "色", "色", "color", ["色"]),
            r("节", "jié", "艹", "草字头", "grass", ["艹", "卩"], note: "Joint / festival."),
            r("芬", "fēn", "艹", "草字头", "grass", ["艹", "分"], phonetic: "分"),
            r("茶", "chá", "艹", "草字头", "grass", ["艹", "人", "木"], note: "Tea."),
            r("药", "yào", "艹", "草字头", "grass", ["艹", "勺"], phonetic: "勺"),
            r("菜", "cài", "艹", "草字头", "grass", ["艹", "采"], phonetic: "采"),
            r("菠", "bō", "艹", "草字头", "grass", ["艹", "波"], phonetic: "波"),
            r("萄", "táo", "艹", "草字头", "grass", ["艹", "匋"], phonetic: "匋"),
            r("葡", "pú", "艹", "草字头", "grass", ["艹", "甫"], phonetic: "甫"),
            r("蓝", "lán", "艹", "草字头", "grass", ["艹", "监"], phonetic: "监"),
            r("薯", "shǔ", "艹", "草字头", "grass", ["艹", "署"], phonetic: "署"),
            r("蛋", "dàn", "虫", "虫", "insect", ["疋", "虫"], note: "Egg."),
            r("行", "xíng", "行", "双人旁", "walk", ["彳", "亍"]),
            r("街", "jiē", "行", "双人旁", "walk", ["行", "圭"], phonetic: "圭"),
            r("表", "biǎo", "衣", "衣", "clothing", ["龶", "衣"], note: "Surface / watch."),
            r("袋", "dài", "衣", "衣", "clothing", ["代", "衣"], phonetic: "代"),
            r("装", "zhuāng", "衣", "衣", "clothing", ["壮", "衣"], phonetic: "壮"),
            r("西", "xī", "襾", "襾", "cover", ["西"], note: "West."),
            r("要", "yào", "襾", "襾", "cover", ["覀", "女"], note: "Want / important."),
            r("见", "jiàn", "见", "见", "see", ["见"]),
            r("解", "jiě", "角", "角", "horn", ["角", "刀", "牛"], note: "Untie / understand."),
            r("认", "rèn", "讠", "言字旁", "speech", ["讠", "人"], phonetic: "人"),
            r("让", "ràng", "讠", "言字旁", "speech", ["讠", "上"], phonetic: "上"),
            r("议", "yì", "讠", "言字旁", "speech", ["讠", "义"], phonetic: "义"),
            r("记", "jì", "讠", "言字旁", "speech", ["讠", "己"], phonetic: "己"),
            r("讲", "jiǎng", "讠", "言字旁", "speech", ["讠", "井"], phonetic: "井"),
            r("讶", "yà", "讠", "言字旁", "speech", ["讠", "牙"], phonetic: "牙"),
            r("许", "xǔ", "讠", "言字旁", "speech", ["讠", "午"], phonetic: "午"),
            r("设", "shè", "讠", "言字旁", "speech", ["讠", "殳"], phonetic: "殳"),
            r("证", "zhèng", "讠", "言字旁", "speech", ["讠", "正"], phonetic: "正"),
            r("识", "shí", "讠", "言字旁", "speech", ["讠", "只"], phonetic: "只"),
            r("诉", "sù", "讠", "言字旁", "speech", ["讠", "斥"], phonetic: "斥"),
            r("词", "cí", "讠", "言字旁", "speech", ["讠", "司"], phonetic: "司"),
            r("试", "shì", "讠", "言字旁", "speech", ["讠", "式"], phonetic: "式"),
            r("话", "huà", "讠", "言字旁", "speech", ["讠", "舌"], phonetic: "舌"),
            r("该", "gāi", "讠", "言字旁", "speech", ["讠", "亥"], phonetic: "亥"),
            r("语", "yǔ", "讠", "言字旁", "speech", ["讠", "吾"], phonetic: "吾"),
            r("请", "qǐng", "讠", "言字旁", "speech", ["讠", "青"], phonetic: "青"),
            r("读", "dú", "讠", "言字旁", "speech", ["讠", "卖"], phonetic: "卖"),
            r("贵", "guì", "贝", "贝", "shell / money", ["中", "一", "贝"], note: "Expensive / noble."),
            r("贸", "mào", "贝", "贝", "shell / money", ["卯", "贝"], phonetic: "卯"),
            r("走", "zǒu", "走", "走", "walk", ["走"]),
            r("起", "qǐ", "走", "走", "walk", ["走", "己"], phonetic: "己"),
            r("趣", "qù", "走", "走", "walk", ["走", "取"], phonetic: "取"),
            r("跌", "diē", "足", "足字旁", "foot", ["足", "失"], phonetic: "失"),
            r("跟", "gēn", "足", "足字旁", "foot", ["足", "艮"], phonetic: "艮"),
            r("路", "lù", "足", "足字旁", "foot", ["足", "各"], phonetic: "各"),
            r("身", "shēn", "身", "身", "body", ["身"]),
            r("车", "chē", "车", "车", "cart", ["车"]),
            r("辩", "biàn", "辛", "辛", "bitter / crime", ["辡", "辛"], note: "Debate; two 辛 with speech in the middle."),
            r("过", "guò", "辶", "走之底", "walking", ["寸", "辶"], note: "Pass; 辶 = walking."),
            r("运", "yùn", "辶", "走之底", "walking", ["云", "辶"], phonetic: "云"),
            r("近", "jìn", "辶", "走之底", "walking", ["斤", "辶"], phonetic: "斤"),
            r("还", "hái", "辶", "走之底", "walking", ["不", "辶"], note: "Still / return."),
            r("进", "jìn", "辶", "走之底", "walking", ["井", "辶"], phonetic: "井"),
            r("远", "yuǎn", "辶", "走之底", "walking", ["元", "辶"], phonetic: "元"),
            r("迷", "mí", "辶", "走之底", "walking", ["米", "辶"], phonetic: "米"),
            r("选", "xuǎn", "辶", "走之底", "walking", ["先", "辶"], phonetic: "先"),
            r("透", "tòu", "辶", "走之底", "walking", ["秀", "辶"], phonetic: "秀"),
            r("通", "tōng", "辶", "走之底", "walking", ["甬", "辶"], phonetic: "甬"),
            r("遇", "yù", "辶", "走之底", "walking", ["禺", "辶"], phonetic: "禺"),
            r("道", "dào", "辶", "走之底", "walking", ["首", "辶"], note: "Way; head + walking."),
            r("部", "bù", "阝", "右耳旁", "town", ["咅", "阝"], phonetic: "咅"),
            r("都", "dū", "阝", "右耳旁", "town", ["者", "阝"], phonetic: "者"),
            r("酒", "jiǔ", "氵", "三点水", "water", ["氵", "酉"], note: "Alcohol; 酉 is a wine vessel."),
            r("酸", "suān", "酉", "酉", "wine vessel", ["酉", "夋"], phonetic: "夋"),
            r("重", "zhòng", "里", "里", "village / inside", ["丿", "一", "里"], note: "Heavy."),
            r("量", "liàng", "里", "里", "village / inside", ["日", "一", "里"], note: "Quantity."),
            r("钥", "yào", "钅", "金字旁", "metal", ["钅", "月"], note: "Key."),
            r("钱", "qián", "钅", "金字旁", "metal", ["钅", "戋"], phonetic: "戋"),
            r("铁", "tiě", "钅", "金字旁", "metal", ["钅", "失"], phonetic: "失"),
            r("锁", "suǒ", "钅", "金字旁", "metal", ["钅", "肖"], phonetic: "肖"),
            r("错", "cuò", "钅", "金字旁", "metal", ["钅", "昔"], phonetic: "昔"),
            r("长", "cháng", "长", "长", "long", ["长"]),
            r("闭", "bì", "门", "门字框", "gate", ["门", "才"], note: "Close."),
            r("问", "wèn", "门", "门字框", "gate", ["门", "口"], note: "Ask; mouth inside the gate."),
            r("间", "jiān", "门", "门字框", "gate", ["门", "日"], note: "Between / room."),
            r("附", "fù", "阝", "左耳旁", "hill / town", ["阝", "付"], phonetic: "付"),
            r("难", "nán", "又", "又", "again / hand", ["又", "隹"], note: "Difficult."),
            r("雨", "yǔ", "雨", "雨", "rain", ["雨"]),
            r("需", "xū", "雨", "雨", "rain", ["雨", "而"], note: "Need."),
            r("非", "fēi", "非", "非", "wrong / not", ["非"]),
            r("面", "miàn", "面", "面", "face", ["面"]),
            r("须", "xū", "页", "页", "head", ["彡", "页"], note: "Must; beard on the head."),
            r("预", "yù", "页", "页", "head", ["予", "页"], phonetic: "予"),
            r("题", "tí", "页", "页", "head", ["是", "页"], phonetic: "是"),
            r("饭", "fàn", "饣", "食字旁", "food", ["饣", "反"], phonetic: "反"),
            r("饮", "yǐn", "饣", "食字旁", "food", ["饣", "欠"], note: "Drink."),
            r("饿", "è", "饣", "食字旁", "food", ["饣", "我"], phonetic: "我"),
            r("馆", "guǎn", "饣", "食字旁", "food", ["饣", "官"], phonetic: "官"),
            r("首", "shǒu", "首", "首", "head", ["首"]),
            r("馨", "xīn", "香", "香", "fragrance", ["殸", "香"]),
            r("马", "mǎ", "马", "马", "horse", ["马"]),
            r("驻", "zhù", "马", "马字旁", "horse", ["马", "主"], phonetic: "主"),
            r("高", "gāo", "高", "高", "tall", ["高"]),
            r("鬼", "guǐ", "鬼", "鬼", "ghost", ["鬼"]),
            r("齐", "qí", "齐", "齐", "even / together", ["齐"]),
            r("龄", "líng", "齿", "齿", "tooth / age", ["齿", "令"], phonetic: "令"),
            r("玫", "méi", "王", "玉字旁", "jade", ["王", "文"], phonetic: "文", note: "玫瑰 = rose. 文 is a historical sound hint; modern sound has drifted. No 女 radical; 妹 has it."),
            r("妹", "mèi", "女", "女字旁", "woman / kneeling woman", ["女", "未"], phonetic: "未", note: "This is the kneeling-woman radical; 玫 does not have it."),
            r("石", "shí", "石", "石", "stone", ["厂", "口"], note: "Stone. Different from 十 (ten).")
        ]
        return Dictionary(uniqueKeysWithValues: rows.map { ($0.character, $0) })
    }()
}

// MARK: - Generated local character facts
//
// Reduced offline extract of Unihan radical/stroke/pinyin fields plus a compact
// component list derived from MIT-licensed IDS data. Curated entries above win.

private struct HanCharacterFact: Sendable {
    let character: String
    let pinyin: String
    let radicalNumber: String
    let radical: String
    let radicalName: String
    let radicalMeaning: String
    let strokes: String
    let components: [String]
    let layout: String?
    let variants: [String]
}

enum HanCharacterFactService {
    static func entry(for character: String) -> ChineseRadicalEntry? {
        guard let fact = table[character] else { return nil }
        let note = fact.strokes.isEmpty
            ? "Local data · Unihan + IDS"
            : "Local data · \(fact.strokes) strokes"
        return ChineseRadicalEntry(
            character: fact.character,
            pinyin: fact.pinyin,
            radical: fact.radical,
            radicalName: fact.radicalName,
            radicalMeaning: fact.radicalMeaning,
            components: fact.components,
            phonetic: nil,
            note: note,
            layout: fact.layout,
            variants: fact.variants
        )
    }

    static func radicalNumber(for character: String) -> Int? {
        guard let value = table[character]?.radicalNumber, !value.isEmpty else { return nil }
        return Int(value)
    }

    static func characters(withRadicalNumber number: Int) -> [String] {
        table.values
            .filter { Int($0.radicalNumber) == number }
            .map(\.character)
    }

    private static let table: [String: HanCharacterFact] = {
        guard let url = Bundle.main.url(forResource: "HanCharacterFacts", withExtension: "txt"),
              let contents = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
        var result: [String: HanCharacterFact] = [:]
        for line in contents.split(whereSeparator: \.isNewline) {
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard columns.count >= 10 else { continue }
            let character = columns[0]
            guard !character.isEmpty else { continue }
            let layout = columns[8].isEmpty ? nil : columns[8]
            let variants = columns[9].split(separator: " ").map(String.init).filter { !$0.isEmpty }
            result[character] = HanCharacterFact(
                character: character,
                pinyin: columns[1],
                radicalNumber: columns[2],
                radical: columns[3],
                radicalName: columns[4],
                radicalMeaning: columns[5],
                strokes: columns[6],
                components: columns[7].split(separator: " ").map(String.init),
                layout: layout,
                variants: variants
            )
        }
        return result
    }()
}

// MARK: - User structure overrides
//
// A plain-text local file lets HT be curated without editing Swift. It is read
// at launch only. Nothing is fetched, uploaded, deleted, or synced.

private enum StructureOverrideService {
    static func entry(for character: String) -> ChineseRadicalEntry? {
        table[character]
    }

    private static let table: [String: ChineseRadicalEntry] = {
        let paths = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        let dir = paths[0].appendingPathComponent("HjarnaTalk", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("structure-overrides.txt")
        if !FileManager.default.fileExists(atPath: url.path) {
            try? template.write(to: url, atomically: true, encoding: .utf8)
        }
        guard let contents = try? String(contentsOf: url, encoding: .utf8) else { return [:] }

        var result: [String: ChineseRadicalEntry] = [:]
        for line in contents.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            let fields = trimmed.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            let character = value(fields, 0)
            guard character.count == 1 else { continue }
            let components = value(fields, 5)
                .split(separator: "+", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let hint = value(fields, 6)
            let note = value(fields, 7)
            let layout = value(fields, 8)
            let variants = value(fields, 9)
                .split(whereSeparator: { $0 == " " || $0 == "," })
                .map(String.init)
                .filter { !$0.isEmpty }
            result[character] = ChineseRadicalEntry(
                character: character,
                pinyin: value(fields, 1),
                radical: value(fields, 2),
                radicalName: value(fields, 3),
                radicalMeaning: value(fields, 4),
                components: components,
                phonetic: hint.isEmpty ? nil : hint,
                note: note.isEmpty ? "Local override" : note,
                layout: layout.isEmpty ? nil : layout,
                variants: variants
            )
        }
        return result
    }()

    private static func value(_ fields: [String], _ index: Int) -> String {
        guard fields.indices.contains(index) else { return "" }
        return fields[index].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let template = """
    # Hjärna Talk local structure overrides
    # Relaunch HT after editing. Local file only: no network, no iCloud, no deletion.
    # character | pinyin | radical | radical name | radical meaning | parts | sound hint | note | layout | variants
    # Uncomment and edit:
    # 晚 | wǎn | 日 | 日 | sun | 日 + 免 | 免 | My own note | left-right |
    """
}
