import Foundation
import SwiftUI

// Focused split from PhraseStore.swift (mechanical, no behavior change).

import Foundation
import Combine
import SwiftUI

/// Human-judged quality of the Chinese in a saved phrase. The badge is only
/// ever written from a pasted AI answer (or a manual override); nothing is
/// evaluated automatically and nothing is ever deleted based on it.
enum ChineseNaturalness: String, CaseIterable, Identifiable {
    case natural = "Natural Chinese"
    case plausible = "Plausible Chinese"
    case questionable = "Crap, maybe meaningful"
    case gibberish = "Complete gibberish"

    var id: String { rawValue }

    var shortLabel: String {
        switch self {
        case .natural: return "Natural"
        case .plausible: return "Plausible"
        case .questionable: return "Crap?"
        case .gibberish: return "Gibberish"
        }
    }

    /// Best-effort reading of a pasted Google answer. Negations are checked
    /// before positives so "not natural" does not become "Natural".
    static func detect(in text: String) -> ChineseNaturalness? {
        let lower = text.lowercased()

        let negativeGibberish = lower.contains("not gibberish") || lower.contains("isn't gibberish")
        if !negativeGibberish,
           lower.contains("gibberish") || lower.contains("nonsense")
            || lower.contains("meaningless") || lower.contains("no meaningful")
            || lower.contains("no actual meaning") || lower.contains("not a real phrase")
            || lower.contains("does not exist") {
            return .gibberish
        }
        // Includes the "No, X is not natural Chinese — it literally means …"
        // style of answer, which is meaningful but wrong rather than gibberish.
        if lower.contains("not natural") || lower.contains("isn't natural")
            || lower.contains("not proper") || lower.contains("not idiomatic")
            || lower.contains("not grammatical") || lower.contains("wrong word order")
            || lower.contains("crap") || lower.contains("maybe meaningful")
            || lower.contains("ungrammatical") || lower.contains("incorrect") {
            return .questionable
        }
        if let exact = allCases.first(where: { lower.contains($0.rawValue.lowercased()) }) {
            return exact
        }
        if lower.contains("natural") || lower.contains("idiomatic") || lower.contains("fluent") {
            return .natural
        }
        if lower.contains("plausible") || lower.contains("understandable") || lower.contains("grammatical") {
            return .plausible
        }
        return nil
    }
}

struct GeneratedTranslationSource: Codable, Equatable {
    let sourceText: String
    let sourceLanguage: String
}

struct SavedPhrase: Identifiable, Codable, Equatable {
    let id: UUID
    var hanzi: String
    var pinyin: String
    var translation: String
    var targetLanguage: String
    var sourceLanguage: String?
    /// Per-row override for the language shown in Phrase Vault. `nil` means
    /// follow the global PV setting (`PhraseStore.rowTranslationLanguage`).
    var displayTranslationLanguage: String?
    var dateAdded: Date
    var generatedTranslations: [String: String]
    var generatedTranslationSources: [String: GeneratedTranslationSource]
    
    var sourcePhraseID: UUID?
    var notes: String?
    var sourceURL: String?
    var sourceTimestamp: Double?

    // Optional naturalness judgement, recorded from a pasted AI answer.
    // The question and raw answer are kept so the user can later check what
    // they actually asked and which similar phrases Google suggested.
    var naturalnessBadge: String?
    var naturalnessNote: String?
    var naturalnessEvaluatedAt: Date?
    var naturalnessQuery: String?
    var naturalnessAnswer: String?
    var naturalnessAlternatives: [String]
    var naturalnessSearchMode: String?   // "ai" or "web"

    init(
        id: UUID = UUID(),
        hanzi: String,
        pinyin: String,
        translation: String,
        targetLanguage: String,
        sourceLanguage: String? = nil,
        displayTranslationLanguage: String? = nil,
        dateAdded: Date = Date(),
        generatedTranslations: [String: String] = [:],
        generatedTranslationSources: [String: GeneratedTranslationSource] = [:],
        sourcePhraseID: UUID? = nil,
        notes: String? = nil,
        sourceURL: String? = nil,
        sourceTimestamp: Double? = nil,
        naturalnessBadge: String? = nil,
        naturalnessNote: String? = nil,
        naturalnessEvaluatedAt: Date? = nil,
        naturalnessQuery: String? = nil,
        naturalnessAnswer: String? = nil,
        naturalnessAlternatives: [String] = [],
        naturalnessSearchMode: String? = nil
    ) {
        self.id = id
        self.hanzi = hanzi
        self.pinyin = pinyin
        self.translation = translation
        self.targetLanguage = targetLanguage
        self.sourceLanguage = sourceLanguage
        self.displayTranslationLanguage = displayTranslationLanguage
        self.dateAdded = dateAdded
        self.generatedTranslations = generatedTranslations
        self.generatedTranslationSources = generatedTranslationSources
        self.sourcePhraseID = sourcePhraseID
        self.notes = notes
        self.sourceURL = sourceURL
        self.sourceTimestamp = sourceTimestamp
        self.naturalnessBadge = naturalnessBadge
        self.naturalnessNote = naturalnessNote
        self.naturalnessEvaluatedAt = naturalnessEvaluatedAt
        self.naturalnessQuery = naturalnessQuery
        self.naturalnessAnswer = naturalnessAnswer
        self.naturalnessAlternatives = naturalnessAlternatives
        self.naturalnessSearchMode = naturalnessSearchMode
    }

    enum CodingKeys: String, CodingKey {
        case id, hanzi, pinyin, translation, targetLanguage, sourceLanguage, displayTranslationLanguage, dateAdded, generatedTranslations, generatedTranslationSources, sourcePhraseID, notes, sourceURL, sourceTimestamp
        case naturalnessBadge, naturalnessNote, naturalnessEvaluatedAt
        case naturalnessQuery, naturalnessAnswer, naturalnessAlternatives, naturalnessSearchMode
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        hanzi = try container.decode(String.self, forKey: .hanzi)
        pinyin = try container.decode(String.self, forKey: .pinyin)
        translation = try container.decode(String.self, forKey: .translation)
        targetLanguage = try container.decode(String.self, forKey: .targetLanguage)
        sourceLanguage = try container.decodeIfPresent(String.self, forKey: .sourceLanguage)
        displayTranslationLanguage = try container.decodeIfPresent(String.self, forKey: .displayTranslationLanguage)
        generatedTranslations = try container.decodeIfPresent([String: String].self, forKey: .generatedTranslations) ?? [:]
        generatedTranslationSources = try container.decodeIfPresent([String: GeneratedTranslationSource].self, forKey: .generatedTranslationSources) ?? [:]
        
        if let decodedDate = try container.decodeIfPresent(Date.self, forKey: .dateAdded) {
            dateAdded = decodedDate
        } else {
            // Fixed calendar & time zone (UTC) so fallback is consistent across machines
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
            var components = DateComponents()
            components.year = 2026
            components.month = 10
            components.day = 1
            dateAdded = calendar.date(from: components) ?? Date()
        }
        
        sourcePhraseID = try container.decodeIfPresent(UUID.self, forKey: .sourcePhraseID)
        notes = try container.decodeIfPresent(String.self, forKey: .notes)
        sourceURL = try container.decodeIfPresent(String.self, forKey: .sourceURL)
        sourceTimestamp = try container.decodeIfPresent(Double.self, forKey: .sourceTimestamp)
        naturalnessBadge = try container.decodeIfPresent(String.self, forKey: .naturalnessBadge)
        naturalnessNote = try container.decodeIfPresent(String.self, forKey: .naturalnessNote)
        naturalnessEvaluatedAt = try container.decodeIfPresent(Date.self, forKey: .naturalnessEvaluatedAt)
        naturalnessQuery = try container.decodeIfPresent(String.self, forKey: .naturalnessQuery)
        naturalnessAnswer = try container.decodeIfPresent(String.self, forKey: .naturalnessAnswer)
        naturalnessAlternatives = try container.decodeIfPresent([String].self, forKey: .naturalnessAlternatives) ?? []
        naturalnessSearchMode = try container.decodeIfPresent(String.self, forKey: .naturalnessSearchMode)
    }

    var playbackSourceLanguage: String {
        if let sourceLanguage, !sourceLanguage.isEmpty {
            return String(sourceLanguage.lowercased().prefix(2))
        }

        let scalars = hanzi.unicodeScalars
        if scalars.contains(where: { (0x4E00...0x9FFF).contains($0.value) }) {
            return "zh"
        }
        if scalars.contains(where: { (0x0400...0x04FF).contains($0.value) }) {
            return "ru"
        }
        return "zh"
    }

    /// Structured source URL for Phrase Vault links. When `sourceTimestamp` is
    /// present it wins over any existing `t=` value so Record Clip phrases open
    /// at the exact captured second.
    var preferredSourceURL: URL? {
        guard let sourceURL,
              !sourceURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              var components = URLComponents(string: sourceURL),
              components.scheme == "http" || components.scheme == "https" else {
            return nil
        }
        if let timestamp = sourceTimestamp, timestamp.isFinite {
            let seconds = max(0, Int(timestamp.rounded(.down)))
            var items = components.queryItems ?? []
            items.removeAll { $0.name == "t" }
            items.append(URLQueryItem(name: "t", value: "\(seconds)s"))
            components.queryItems = items
        }
        return components.url
    }

    /// Legacy notes-based URL parsing, kept intact for older phrases.
    var notesURLs: [URL] {
        let notes = Self.strippingEvaluationBlock(from: notes)
        guard !notes.isEmpty else { return [] }
        var urls: [URL] = []
        for word in notes.components(separatedBy: .whitespacesAndNewlines) {
            let cleanString = word.trimmingCharacters(in: CharacterSet.punctuationCharacters.subtracting(CharacterSet(charactersIn: "?&=_/.#")))
            if cleanString.hasPrefix("http://") || cleanString.hasPrefix("https://"), let url = URL(string: cleanString), !urls.contains(url) {
                urls.append(url)
            }
        }
        return urls
    }

    /// Link priority for Phrase Vault's red YouTube pill: structured
    /// `sourceURL` first, falling back to parsing `notes` when nil/empty.
    var pvLinkURLs: [URL] {
        if let preferredSourceURL { return [preferredSourceURL] }
        return notesURLs
    }
}

extension URL {
    var htIsYouTubeLink: Bool {
        let text = absoluteString
        return text.contains("youtube.com") || text.contains("youtu.be")
    }
}

struct PlaybackTranslation: Identifiable, Equatable {
    let id: String
    let label: String
    let languageCode: String
    let text: String
}

struct Playlist: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var orderedPhraseIDs: [UUID]
    var phraseBreakdowns: [UUID: PhraseBreakdown]
    var dateFilter: PlaylistDateFilter?

    init(
        id: UUID = UUID(),
        name: String,
        orderedPhraseIDs: [UUID] = [],
        phraseBreakdowns: [UUID: PhraseBreakdown] = [:],
        dateFilter: PlaylistDateFilter? = nil
    ) {
        self.id = id
        self.name = name
        self.orderedPhraseIDs = orderedPhraseIDs
        self.phraseBreakdowns = phraseBreakdowns
        self.dateFilter = dateFilter
    }

    enum CodingKeys: String, CodingKey {
        case id, name, orderedPhraseIDs, phraseBreakdowns, dateFilter
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        orderedPhraseIDs = try container.decodeIfPresent([UUID].self, forKey: .orderedPhraseIDs) ?? []
        phraseBreakdowns = try container.decodeIfPresent([UUID: PhraseBreakdown].self, forKey: .phraseBreakdowns) ?? [:]
        dateFilter = try container.decodeIfPresent(PlaylistDateFilter.self, forKey: .dateFilter)
    }
}

struct PlaylistDateFilter: Codable, Equatable {
    enum Kind: String, Codable {
        case trailingDays
        case yesterday
        case previousCalendarWeek
        case fixedRange
    }

    var commandKey: String
    var kind: Kind
    var dayCount: Int?
    var startDate: Date?
    var endDateExclusive: Date?

    func includes(_ date: Date, now: Date, calendar: Calendar) -> Bool {
        switch kind {
        case .trailingDays:
            guard let dayCount,
                  let start = calendar.date(byAdding: .day, value: -dayCount, to: now) else { return false }
            return date >= start && date <= now
        case .yesterday:
            let today = calendar.startOfDay(for: now)
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: today) else { return false }
            return date >= yesterday && date < today
        case .previousCalendarWeek:
            guard let thisWeekStart = calendar.dateInterval(of: .weekOfYear, for: now)?.start,
                  let lastWeekStart = calendar.date(byAdding: .weekOfYear, value: -1, to: thisWeekStart) else { return false }
            return date >= lastWeekStart && date < thisWeekStart
        case .fixedRange:
            guard let startDate, let endDateExclusive else { return false }
            return date >= startDate && date < endDateExclusive
        }
    }
}

struct RecapPlaylistRequest {
    let name: String
    let filter: PlaylistDateFilter

    static func parse(_ command: String, calendar: Calendar) throws -> RecapPlaylistRequest {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let period: String
        if trimmed.lowercased().hasPrefix("recap ") {
            period = String(trimmed.dropFirst("recap ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            period = trimmed
        }

        let normalizedPeriod = period.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        if normalizedPeriod == "yesterday" {
            return RecapPlaylistRequest(
                name: "Recap yesterday",
                filter: PlaylistDateFilter(commandKey: "yesterday", kind: .yesterday, dayCount: nil, startDate: nil, endDateExclusive: nil)
            )
        }

        if normalizedPeriod == "last week" {
            return RecapPlaylistRequest(
                name: "Recap last week",
                filter: PlaylistDateFilter(commandKey: "last-week", kind: .previousCalendarWeek, dayCount: nil, startDate: nil, endDateExclusive: nil)
            )
        }

        let parts = normalizedPeriod.split(separator: " ")
        if parts.count == 2,
           let days = Int(parts[0]), days > 0,
           (parts[1] == "day" || parts[1] == "days") {
            return RecapPlaylistRequest(
                name: "Recap \(days) days",
                filter: PlaylistDateFilter(commandKey: "days:\(days)", kind: .trailingDays, dayCount: days, startDate: nil, endDateExclusive: nil)
            )
        }

        if parts.count == 2,
           let year = Int(parts[1]), (1000...9999).contains(year),
           let month = monthNumber(named: String(parts[0]), calendar: calendar) {
            var components = DateComponents()
            components.year = year
            components.month = month
            components.day = 1
            guard let start = calendar.date(from: components),
                  let end = calendar.date(byAdding: .month, value: 1, to: start) else {
                throw RecapCommandError.invalidPeriod
            }

            let monthName = monthName(for: start, calendar: calendar)
            return RecapPlaylistRequest(
                name: "Recap \(monthName) \(year)",
                filter: PlaylistDateFilter(
                    commandKey: String(format: "month:%04d-%02d", year, month),
                    kind: .fixedRange,
                    dayCount: nil,
                    startDate: start,
                    endDateExclusive: end
                )
            )
        }

        throw RecapCommandError.invalidPeriod
    }

    private static func monthNumber(named name: String, calendar: Calendar) -> Int? {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        let localizedNames = formatter.monthSymbols + formatter.shortMonthSymbols
        formatter.locale = Locale(identifier: "en_US")
        let englishNames = formatter.monthSymbols + formatter.shortMonthSymbols
        let names = localizedNames + englishNames
        return names.firstIndex(where: { $0.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }).map { $0 % 12 + 1 }
    }

    private static func monthName(for date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US")
        formatter.dateFormat = "MMMM"
        return formatter.string(from: date)
    }
}

enum RecapCommandError: LocalizedError {
    case invalidPeriod

    var errorDescription: String? {
        "Use “Recap 7 days”, “Recap yesterday”, “Recap last week”, or “Recap June 2026”."
    }
}

struct PhraseBreakdown: Codable, Equatable {
    var steps: [PhraseBreakdownStep]
}

struct PhraseBreakdownStep: Identifiable, Codable, Equatable {
    var id: UUID
    var text: String
    var pauseBefore: Double
    var pauseAfter: Double

    init(id: UUID = UUID(), text: String, pauseBefore: Double = 0, pauseAfter: Double = 0) {
        self.id = id
        self.text = text
        self.pauseBefore = pauseBefore
        self.pauseAfter = pauseAfter
    }
}

struct PVSettings: Codable, Equatable {
    var pimsleurEnabled = false
    var customBreakdownEnabled = false
    var repeatCount = 3
    var translationBeforeEnabled = false
    var translationAfterEnabled = false
    var voiceMode = "Selected"
    var translationLanguages = ["areaB"]
    /// Language shown on Phrase Vault rows unless a row overrides it.
    var rowTranslationLanguage = "areaB"
    var activePlaylistID: UUID?
    var showingPlaylistOnly = true
    var showingPhraseDates = false
    var showingPhraseNumbers = false
    var tvFontScale: Double = 1.0
    /// Trackpad/mouse-wheel scroll multiplier for the Phrase Vault list.
    var scrollSpeed: Double = 1.0

    enum CodingKeys: String, CodingKey {
        case pimsleurEnabled, customBreakdownEnabled, repeatCount, translationBeforeEnabled
        case translationAfterEnabled, voiceMode, translationLanguages, rowTranslationLanguage, activePlaylistID, showingPlaylistOnly, showingPhraseDates, showingPhraseNumbers, tvFontScale, scrollSpeed
    }

    init(
        pimsleurEnabled: Bool = false,
        customBreakdownEnabled: Bool = false,
        repeatCount: Int = 3,
        translationBeforeEnabled: Bool = false,
        translationAfterEnabled: Bool = false,
        voiceMode: String = "Selected",
        translationLanguages: [String] = ["areaB"],
        rowTranslationLanguage: String = "areaB",
        activePlaylistID: UUID? = nil,
        showingPlaylistOnly: Bool = true,
        showingPhraseDates: Bool = false,
        showingPhraseNumbers: Bool = false,
        tvFontScale: Double = 1.0,
        scrollSpeed: Double = 1.0
    ) {
        self.pimsleurEnabled = pimsleurEnabled
        self.customBreakdownEnabled = customBreakdownEnabled
        self.repeatCount = repeatCount
        self.translationBeforeEnabled = translationBeforeEnabled
        self.translationAfterEnabled = translationAfterEnabled
        self.voiceMode = voiceMode
        self.translationLanguages = translationLanguages
        self.rowTranslationLanguage = rowTranslationLanguage
        self.activePlaylistID = activePlaylistID
        self.showingPlaylistOnly = showingPlaylistOnly
        self.showingPhraseDates = showingPhraseDates
        self.showingPhraseNumbers = showingPhraseNumbers
        self.tvFontScale = tvFontScale
        self.scrollSpeed = scrollSpeed
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pimsleurEnabled = try container.decodeIfPresent(Bool.self, forKey: .pimsleurEnabled) ?? false
        customBreakdownEnabled = try container.decodeIfPresent(Bool.self, forKey: .customBreakdownEnabled) ?? false
        repeatCount = try container.decodeIfPresent(Int.self, forKey: .repeatCount) ?? 3
        translationBeforeEnabled = try container.decodeIfPresent(Bool.self, forKey: .translationBeforeEnabled) ?? false
        translationAfterEnabled = try container.decodeIfPresent(Bool.self, forKey: .translationAfterEnabled) ?? false
        voiceMode = try container.decodeIfPresent(String.self, forKey: .voiceMode) ?? "Selected"
        translationLanguages = try container.decodeIfPresent([String].self, forKey: .translationLanguages) ?? ["areaB"]
        rowTranslationLanguage = try container.decodeIfPresent(String.self, forKey: .rowTranslationLanguage) ?? "areaB"
        activePlaylistID = try container.decodeIfPresent(UUID.self, forKey: .activePlaylistID)
        showingPlaylistOnly = try container.decodeIfPresent(Bool.self, forKey: .showingPlaylistOnly) ?? true
        showingPhraseDates = try container.decodeIfPresent(Bool.self, forKey: .showingPhraseDates) ?? false
        showingPhraseNumbers = try container.decodeIfPresent(Bool.self, forKey: .showingPhraseNumbers) ?? false
        tvFontScale = try container.decodeIfPresent(Double.self, forKey: .tvFontScale) ?? 1.0
        scrollSpeed = try container.decodeIfPresent(Double.self, forKey: .scrollSpeed) ?? 1.0
    }
}

