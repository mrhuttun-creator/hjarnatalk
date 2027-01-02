import Foundation

/// A character-linked train through the phrases the learner already saved.
/// It uses only Phrase Vault data and CC-CEDICT character glosses: no AI, no
/// network, no new dictionary. The chain prefers phrases marked natural over
/// plausible over unchecked, and skips phrases explicitly marked as poor.
@MainActor
enum ChineseVaultTrainService {

    private struct VaultPhrase {
        let id: UUID
        let hanzi: String
        let pinyin: String
        let translation: String
        let translationLanguage: String?
        let generatedTranslations: [String: String]
        let badge: String?
        let badgeNote: String?
        let note: String?
        let dateAdded: Date
        let contentPositions: [(character: Character, position: Int)]
        let contentCharacters: Set<Character>
    }

    private struct Bridge {
        let character: Character
        let position: Int
        let pinyin: String?
    }

    private struct RouteStep {
        let index: Int
        let bridge: Bridge?
    }

    private static let lastShownKey = "ChineseTrain.vaultLastShown"
    private static let routeBudget = 20_000

    /// Builds up to `limit` vault cards. The current Area A/B text is the
    /// starting point when a saved phrase matches or overlaps it; otherwise
    /// the newest tour starts from the least recently shown phrase.
    static func train(
        from text: String,
        limit: Int = 5,
        offset: Int = 0,
        targetLanguage: String
    ) async -> [ChineseTrainLink] {
        let phrases = loadPhrases(targetLanguage: targetLanguage)
        guard phrases.count >= 2 else { return [] }

        var byCharacter: [Character: [Int]] = [:]
        for (index, phrase) in phrases.enumerated() {
            for character in phrase.contentCharacters {
                byCharacter[character, default: []].append(index)
            }
        }

        guard let seed = seedIndex(
            for: text,
            phrases: phrases,
            offset: offset
        ) else {
            return []
        }

        let target = min(max(limit, 2), 12)
        let path = route(
            from: seed,
            phrases: phrases,
            byCharacter: byCharacter,
            target: target,
            offset: offset
        )

        var links: [ChineseTrainLink] = []
        for step in path {
            let phrase = phrases[step.index]
            var bridgePinyin: String?
            var bridgeGloss: String?

            if let bridge = step.bridge {
                bridgePinyin = bridge.pinyin
                bridgeGloss = await ChineseDriftService.shared.characterGloss(
                    for: bridge.character,
                    pinyin: bridge.pinyin
                )
            }

            links.append(
                ChineseTrainLink(
                    source: .vault,
                    word: phrase.hanzi,
                    pinyin: phrase.pinyin,
                    gloss: phrase.translation,
                    bridge: step.bridge.map { String($0.character) },
                    bridgePosition: step.bridge?.position,
                    bridgePinyin: bridgePinyin,
                    bridgeGloss: bridgeGloss,
                    phraseID: phrase.id,
                    translationLanguage: phrase.translationLanguage,
                    generatedTranslations: phrase.generatedTranslations,
                    naturalnessBadge: phrase.badge,
                    naturalnessNote: phrase.badgeNote,
                    note: phrase.note,
                    dateAdded: phrase.dateAdded
                )
            )
        }

        markShown(path.map { phrases[$0.index].id })
        return links
    }

    // MARK: - Vault

    private static func loadPhrases(targetLanguage: String) -> [VaultPhrase] {
        let chinese = PhraseStore.shared.phrases.filter {
            $0.hanzi.containsChineseCharacters
        }

        // The vault can hold the same hanzi with several target languages.
        // Prefer the entry in the language currently being studied, then the
        // more natural one, then the newest.
        var byHanzi: [String: SavedPhrase] = [:]
        for phrase in chinese {
            let key = ChineseTrainText.compactHanzi(phrase.hanzi)
            guard !key.isEmpty else { continue }

            if let existing = byHanzi[key] {
                if phraseScore(phrase, targetLanguage: targetLanguage)
                    < phraseScore(existing, targetLanguage: targetLanguage) {
                    byHanzi[key] = phrase
                }
            } else {
                byHanzi[key] = phrase
            }
        }

        return byHanzi.values.compactMap { phrase in
            let badge = normalizedBadge(phrase.naturalnessBadge)
            guard badge != "crap, maybe meaningful" else { return nil }

            let hanzi = phrase.hanzi.trimmingCharacters(in: .whitespacesAndNewlines)
            let positions = ChineseTrainText.contentPositions(in: hanzi)
            guard !positions.isEmpty else { return nil }

            let pinyin = phrase.pinyin.trimmingCharacters(in: .whitespacesAndNewlines)
            let generated = phrase.generatedTranslations.filter {
                !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }

            let storedTranslation = phrase.translation.trimmingCharacters(in: .whitespacesAndNewlines)
            let translation: String
            let language: String?
            if !storedTranslation.isEmpty {
                translation = storedTranslation
                language = phrase.targetLanguage
            } else if let first = generated.first {
                translation = first.value
                language = first.key
            } else {
                translation = ""
                language = nil
            }

            return VaultPhrase(
                id: phrase.id,
                hanzi: hanzi,
                pinyin: pinyin.isEmpty ? hanzi.pinyin : pinyin,
                translation: translation,
                translationLanguage: language,
                generatedTranslations: generated,
                badge: phrase.naturalnessBadge?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .nilIfEmpty,
                badgeNote: phrase.naturalnessNote?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .nilIfEmpty,
                note: phrase.notes?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .nilIfEmpty,
                dateAdded: phrase.dateAdded,
                contentPositions: positions,
                contentCharacters: Set(positions.map(\.character))
            )
        }
    }

    private static func phraseScore(
        _ phrase: SavedPhrase,
        targetLanguage: String
    ) -> (Int, Int, TimeInterval) {
        let target = String(targetLanguage.lowercased().prefix(2))
        let phraseLanguage = String(phrase.targetLanguage.lowercased().prefix(2))
        let languageMatch = phraseLanguage == target ? 0 : 1
        return (
            languageMatch,
            badgeRank(phrase.naturalnessBadge),
            -phrase.dateAdded.timeIntervalSince1970
        )
    }

    // MARK: - Seed

    private static func seedIndex(
        for text: String,
        phrases: [VaultPhrase],
        offset: Int
    ) -> Int? {
        guard !phrases.isEmpty else { return nil }

        let converted = text.convertingDigitsToHanzi
        let compact = ChineseTrainText.compactHanzi(converted)

        if !compact.isEmpty {
            if let exact = phrases.firstIndex(where: {
                ChineseTrainText.compactHanzi($0.hanzi) == compact
            }) {
                return exact
            }

            let textCharacters = Set(compact.filter { ChineseTrainText.isContent($0) })
            if !textCharacters.isEmpty {
                let matches = phrases.indices.filter {
                    !phrases[$0].contentCharacters.isDisjoint(with: textCharacters)
                }
                if !matches.isEmpty {
                    let sorted = matches.sorted { lhs, rhs in
                        let left = phrases[lhs]
                        let right = phrases[rhs]
                        let leftOverlap = left.contentCharacters
                            .intersection(textCharacters).count
                        let rightOverlap = right.contentCharacters
                            .intersection(textCharacters).count

                        if leftOverlap != rightOverlap {
                            return leftOverlap > rightOverlap
                        }
                        if badgeRank(left.badge) != badgeRank(right.badge) {
                            return badgeRank(left.badge) < badgeRank(right.badge)
                        }
                        if lastShown(left.id) != lastShown(right.id) {
                            return lastShown(left.id) < lastShown(right.id)
                        }
                        return left.hanzi.count < right.hanzi.count
                    }
                    return sorted[offset % min(sorted.count, 8)]
                }
            }
        }

        let sorted = phrases.indices.sorted { lhs, rhs in
            let left = phrases[lhs]
            let right = phrases[rhs]
            if badgeRank(left.badge) != badgeRank(right.badge) {
                return badgeRank(left.badge) < badgeRank(right.badge)
            }
            if lastShown(left.id) != lastShown(right.id) {
                return lastShown(left.id) < lastShown(right.id)
            }
            return left.hanzi.count < right.hanzi.count
        }
        return sorted[offset % min(sorted.count, 8)]
    }

    // MARK: - Route

    private static func route(
        from seed: Int,
        phrases: [VaultPhrase],
        byCharacter: [Character: [Int]],
        target: Int,
        offset: Int
    ) -> [RouteStep] {
        var best: [RouteStep] = [RouteStep(index: seed, bridge: nil)]
        var visited: Set<Int> = [seed]
        var budget = routeBudget

        func walk(_ current: Int, _ path: [RouteStep]) {
            if path.count > best.count {
                best = path
            }
            guard path.count < target, budget > 0 else { return }

            let options = transitions(
                from: current,
                phrases: phrases,
                byCharacter: byCharacter,
                visited: visited,
                offset: offset
            )

            for (bridge, next) in options {
                budget -= 1
                guard budget > 0 else { return }
                guard !visited.contains(next) else { continue }

                visited.insert(next)
                walk(next, path + [RouteStep(index: next, bridge: bridge)])
                visited.remove(next)

                if best.count == target { return }
            }
        }

        walk(seed, best)
        return best
    }

    private static func transitions(
        from index: Int,
        phrases: [VaultPhrase],
        byCharacter: [Character: [Int]],
        visited: Set<Int>,
        offset: Int
    ) -> [(Bridge, Int)] {
        let phrase = phrases[index]
        var options: [(Bridge, Int)] = []

        for entry in phrase.contentPositions {
            let partners = (byCharacter[entry.character] ?? []).filter {
                $0 != index && !visited.contains($0)
            }
            guard !partners.isEmpty else { continue }

            let sorted = partners.sorted {
                partnerScore($0, phrases: phrases) < partnerScore($1, phrases: phrases)
            }
            let rotated = rotate(sorted, by: offset)
            let reading = ChineseTrainText.syllable(
                in: phrase.hanzi,
                pinyin: phrase.pinyin,
                at: entry.position
            )
            let bridge = Bridge(
                character: entry.character,
                position: entry.position,
                pinyin: reading
            )

            for partner in rotated.prefix(3) {
                options.append((bridge, partner))
            }
        }

        return options.sorted { lhs, rhs in
            let left = partnerScore(lhs.1, phrases: phrases)
            let right = partnerScore(rhs.1, phrases: phrases)
            if left != right { return left < right }
            return lhs.0.position < rhs.0.position
        }
    }

    private static func partnerScore(
        _ index: Int,
        phrases: [VaultPhrase]
    ) -> (Int, Int, TimeInterval, String) {
        let phrase = phrases[index]
        return (
            badgeRank(phrase.badge),
            phrase.hanzi.count,
            lastShown(phrase.id),
            phrase.hanzi
        )
    }

    private static func rotate<T>(_ values: [T], by offset: Int) -> [T] {
        guard values.count > 1 else { return values }
        let shift = ((offset % values.count) + values.count) % values.count
        guard shift != 0 else { return values }
        return Array(values[shift...] + values[..<shift])
    }

    // MARK: - Naturalness

    private static func normalizedBadge(_ badge: String?) -> String? {
        badge?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .nilIfEmpty
    }

    private static func badgeRank(_ badge: String?) -> Int {
        switch normalizedBadge(badge) {
        case "natural chinese": return 0
        case "plausible chinese": return 1
        default: return 2
        }
    }

    // MARK: - Resurfacing

    private static var shownCache: [String: Double]?

    private static func shownTimes() -> [String: Double] {
        if let shownCache { return shownCache }
        let stored = UserDefaults.standard.dictionary(forKey: lastShownKey) ?? [:]
        var result: [String: Double] = [:]
        for (key, value) in stored {
            if let number = value as? NSNumber {
                result[key] = number.doubleValue
            }
        }
        shownCache = result
        return result
    }

    private static func lastShown(_ id: UUID) -> TimeInterval {
        shownTimes()[id.uuidString] ?? 0
    }

    private static func markShown(_ ids: [UUID]) {
        var dictionary = shownTimes()
        let now = Date().timeIntervalSince1970
        for (index, id) in ids.enumerated() {
            dictionary[id.uuidString] = now + Double(index) * 0.001
        }
        shownCache = dictionary
        UserDefaults.standard.set(dictionary, forKey: lastShownKey)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
