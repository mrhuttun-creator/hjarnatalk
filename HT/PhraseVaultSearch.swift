import SwiftUI
import AppKit

enum VaultSearchMode {
    case text
    case sound
}

/// A radical or component that actually occurs in the user's own saved
/// phrases, with how many phrases contain it. Drives the Vault radical picker:
/// "that component looks familiar → where have I seen it before?"
private struct VaultRadicalHit: Identifiable {
    let glyph: String
    let number: Int?
    let name: String
    let count: Int
    var id: String { "\(glyph)-\(number.map(String.init) ?? "none")" }
}

private enum VaultRadicalIndex {
    /// Harvest radicals, components and their Kangxi numbers from every
    /// character in every saved phrase. Local data only — no analysis calls.
    static func hits(in phrases: [SavedPhrase]) -> [VaultRadicalHit] {
        struct Accumulated {
            var count = 0
            var number: Int?
            var name: String?
        }
        var groups: [String: Accumulated] = [:]

        for phrase in phrases {
            var seenInPhrase: Set<String> = []
            for character in phrase.hanzi {
                guard ChineseDriftService.isHanzi(character) else { continue }
                let char = String(character)
                guard let entry = ChineseRadicalService.entry(for: char) else { continue }
                let glyphs = [entry.radical] + entry.components
                for glyph in glyphs where ChineseDriftService.isHanzi(Character(glyph)) {
                    seenInPhrase.insert(glyph)
                    if groups[glyph] == nil {
                        let number = HanCharacterFactService.radicalNumber(for: glyph)
                        groups[glyph] = Accumulated(
                            number: number,
                            name: number.map { "Radical \($0)" } ?? "Component"
                        )
                    }
                }
            }
            for glyph in seenInPhrase {
                groups[glyph]?.count += 1
            }
        }

        return groups.map { glyph, value in
            VaultRadicalHit(
                glyph: glyph,
                number: value.number,
                name: value.name ?? "Component",
                count: value.count
            )
        }
        .sorted { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            if let a = lhs.number, let b = rhs.number { return a < b }
            return lhs.glyph.localizedStandardCompare(rhs.glyph) == .orderedAscending
        }
    }
}

struct VaultRadicalPickerView: View {
    let phrases: [SavedPhrase]
    let onPick: (String) -> Void

    @State private var filter = ""
    @Environment(\.dismiss) private var dismiss

    private var hits: [VaultRadicalHit] {
        let all = VaultRadicalIndex.hits(in: phrases)
        let query = filter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return all }
        return all.filter { hit in
            hit.glyph.localizedStandardContains(query)
                || hit.name.localizedStandardContains(query)
                || hit.number.map { String($0).contains(query) } ?? false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Radicals & components in your saved phrases")
                .font(.headline)
            Text("Pick one to find where you've seen it.")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Filter by glyph, name or number", text: $filter)
                .textFieldStyle(.roundedBorder)
                .frame(width: 260)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(hits) { hit in
                        HStack(spacing: 8) {
                            Button {
                                onPick(hit.glyph)
                                dismiss()
                            } label: {
                                HStack(spacing: 8) {
                                    Text(hit.glyph)
                                        .font(.system(size: 22))
                                        .frame(width: 30, alignment: .center)
                                    VStack(alignment: .leading, spacing: 0) {
                                        Text(hit.name)
                                            .font(.caption)
                                        if let number = hit.number {
                                            Text("Kangxi \(number)")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    Text("\(hit.count)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .pointingHandCursor()

                            Button {
                                HTGoogleAI.openHanziCraft(hit.glyph)
                            } label: {
                                Text("HC")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Open \(hit.glyph) in HanziCraft")
                            .accessibilityLabel("Open \(hit.glyph) in HanziCraft")
                        }
                    }
                }
            }
            .frame(width: 280, height: 300)
        }
        .padding(12)
    }
}

/// Positional/simplified radical variant families for search equivalence:
/// 亻 is the word-initial form of 人, 氵 of 水, 扌 of 手, and so on.
private enum VaultSearchRadicalAliases {
    static let groups: [[String]] = [
        ["人", "亻"], ["水", "氵"], ["手", "扌"], ["心", "忄"], ["犬", "犭"],
        ["示", "礻"], ["衣", "衤"], ["火", "灬"], ["刀", "刂"], ["金", "钅"],
        ["食", "饣"], ["糸", "纟"], ["辶", "廴"], ["阜", "邑", "阝"],
        ["馬", "马"], ["鳥", "鸟"], ["魚", "鱼"], ["門", "门"], ["頁", "页"],
        ["風", "风"], ["飛", "飞"], ["龍", "龙"], ["龜", "龟"]
    ]
}

extension SavedPhrase {
    /// Vault search predicate shared by the list filter, search-match
    /// anchoring, and search-results playback so they cannot drift apart.
    /// A single-character Hanzi query also matches by radical: any phrase
    /// character whose dictionary radical equals the query's normalized
    /// radical (variant forms such as 亻 normalize to 人), or whose
    /// components contain the query glyph.
    func matchesVaultSearch(_ rawQuery: String) -> Bool {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return false }

        if hanzi.localizedStandardContains(query)
            || pinyin.localizedStandardContains(query)
            || translation.localizedStandardContains(query)
            || (notes?.localizedStandardContains(query) ?? false)
            || generatedTranslations.values.contains(where: { $0.localizedStandardContains(query) }) {
            return true
        }

        guard query.count == 1,
              let scalar = query.unicodeScalars.first,
              Self.isHanziScalar(scalar) else {
            return false
        }

        let queryRadical = ChineseRadicalService.entry(for: query)?.radical ?? query

        // Radical glyphs have positional/simplified variants (亻 for 人,
        // 氵 for 水, …) and generated facts use Kangxi forms (⼈, ⾡, …),
        // while curated entries use canonical forms. Expand the query to
        // its equivalence set and also match by radical number, which is
        // form-independent (辶/这 = 162, 亻/人/你 = 9).
        var equivalents: Set<String> = [query, queryRadical]
        for group in VaultSearchRadicalAliases.groups where group.contains(query) || group.contains(queryRadical) {
            equivalents.formUnion(group)
        }
        let queryNumber = HanCharacterFactService.radicalNumber(for: query)
            ?? HanCharacterFactService.radicalNumber(for: queryRadical)

        return hanzi.contains { character in
            guard character.unicodeScalars.contains(where: Self.isHanziScalar) else { return false }
            guard let entry = ChineseRadicalService.entry(for: String(character)) else { return false }
            if equivalents.contains(entry.radical)
                || entry.components.contains(where: { equivalents.contains($0) }) {
                return true
            }
            if let queryNumber,
               HanCharacterFactService.radicalNumber(for: String(character)) == queryNumber {
                return true
            }
            return false
        }
    }

    /// Sound-mode predicate: the phrase contains any character from the
    /// query character's homophone set (Phrase Vault Sound search).
    func matchesVaultSoundSearch(_ homophones: Set<String>) -> Bool {
        guard !homophones.isEmpty else { return false }
        return hanzi.contains { homophones.contains(String($0)) }
    }

    /// Literal substring matches using the same loose matching as Vault search
    /// so `de` highlights `dé` / `děi` in pinyin.
    static func vaultLiteralMatchRanges(in text: String, query: String) -> [Range<String.Index>] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        let nsText = text as NSString
        let options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        var ranges: [Range<String.Index>] = []
        var location = 0
        while location <= nsText.length {
            let found = nsText.range(
                of: needle,
                options: options,
                range: NSRange(location: location, length: nsText.length - location)
            )
            guard found.location != NSNotFound else { break }
            guard found.length > 0 else { location += 1; continue }
            if let range = Range(found, in: text) {
                ranges.append(range)
            }
            location = found.location + found.length
        }
        return ranges
    }

    /// Exact character ranges in `hanzi` that caused a Vault search match,
    /// mirroring `matchesVaultSearch` / `matchesVaultSoundSearch` so row
    /// highlights never drift from the filter.
    func vaultSearchHanziMatchRanges(query: String, soundHomophones: Set<String>) -> [Range<String.Index>] {
        if !soundHomophones.isEmpty {
            return hanzi.indices
                .filter { soundHomophones.contains(String(hanzi[$0])) }
                .map { $0..<hanzi.index(after: $0) }
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let literal = Self.vaultLiteralMatchRanges(in: hanzi, query: trimmed)
        if !literal.isEmpty { return literal }

        guard trimmed.count == 1,
              let scalar = trimmed.unicodeScalars.first,
              Self.isHanziScalar(scalar) else { return [] }
        let queryRadical = ChineseRadicalService.entry(for: trimmed)?.radical ?? trimmed
        var equivalents: Set<String> = [trimmed, queryRadical]
        for group in VaultSearchRadicalAliases.groups where group.contains(trimmed) || group.contains(queryRadical) {
            equivalents.formUnion(group)
        }
        let queryNumber = HanCharacterFactService.radicalNumber(for: trimmed)
            ?? HanCharacterFactService.radicalNumber(for: queryRadical)
        return hanzi.indices.compactMap { index in
            let character = String(hanzi[index])
            guard character.unicodeScalars.contains(where: Self.isHanziScalar) else { return nil }
            guard let entry = ChineseRadicalService.entry(for: character) else { return nil }
            let matches = equivalents.contains(entry.radical)
                || entry.components.contains(where: { equivalents.contains($0) })
                || (queryNumber.map { HanCharacterFactService.radicalNumber(for: character) == $0 } ?? false)
            return matches ? index..<hanzi.index(after: index) : nil
        }
    }

    private static func isHanziScalar(_ scalar: UnicodeScalar) -> Bool {
        (0x3400...0x4DBF).contains(scalar.value)
            || (0x4E00...0x9FFF).contains(scalar.value)
            || (0x20000...0x2A6DF).contains(scalar.value)
    }
}

// MARK: - Saved Phrases List
