import Foundation
import SwiftUI
import AVFoundation

// Focused split from PhraseStore.swift (mechanical, no behavior change).
extension SavedPhrase {
    private static let evaluationStart = "--- HT evaluation"
    private static let evaluationEnd = "--- /HT evaluation ---"

    var hasEvaluationDetails: Bool {
        naturalnessBadge != nil
            || naturalnessQuery != nil
            || naturalnessAnswer != nil
            || !naturalnessAlternatives.isEmpty
            || naturalnessNote != nil
    }

    /// A compact, delimited copy of the evaluation for the ordinary Notes field.
    /// The markers make it replaceable instead of piling up on repeated copies.
    var evaluationSummary: String? {
        guard hasEvaluationDetails else { return nil }
        var lines: [String] = []
        if let date = naturalnessEvaluatedAt {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .short
            let mode = naturalnessSearchMode == "web" ? " · Web"
                : naturalnessSearchMode == "ai" ? " · AI Mode" : ""
            lines.append("--- HT evaluation \(formatter.string(from: date))\(mode) ---")
        } else {
            lines.append(Self.evaluationStart)
        }
        if let badge = naturalnessBadge { lines.append("Rating: \(badge)") }
        if let query = naturalnessQuery, !query.isEmpty { lines.append("Question: \(query)") }
        if let note = naturalnessNote, !note.isEmpty { lines.append("Reason: \(note)") }
        if !naturalnessAlternatives.isEmpty {
            lines.append("Similar: \(naturalnessAlternatives.joined(separator: " · "))")
        }
        if let answer = naturalnessAnswer, !answer.isEmpty {
            let flat = answer.replacingOccurrences(of: "\n", with: " ")
            let clipped = flat.count > 500 ? String(flat.prefix(500)) + "…" : flat
            lines.append("Answer: \(clipped)")
        }
        lines.append(Self.evaluationEnd)
        return lines.joined(separator: "\n")
    }

    static func strippingEvaluationBlock(from notes: String?) -> String {
        guard let notes, !notes.isEmpty else { return "" }
        var result = notes
        while let start = result.range(of: evaluationStart),
              let end = result.range(of: evaluationEnd, range: start.upperBound..<result.endIndex) {
            var removalStart = start.lowerBound
            if result[..<removalStart].hasSuffix("\n\n") {
                removalStart = result.index(removalStart, offsetBy: -2)
            }
            result.removeSubrange(removalStart..<end.upperBound)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// User's own notes first, then a fresh evaluation block (if any).
    func notesIncludingEvaluation(_ notes: String?) -> String {
        let base = Self.strippingEvaluationBlock(from: notes)
        guard let summary = evaluationSummary else { return base }
        return base.isEmpty ? summary : base + "\n\n" + summary
    }
}

extension PhraseStore {
    func copyEvaluationIntoNotes(for id: UUID) {
        guard let index = phrases.firstIndex(where: { $0.id == id }) else { return }
        let phrase = phrases[index]
        let merged = phrase.notesIncludingEvaluation(phrase.notes)
        guard merged != (phrase.notes ?? "") else { return }
        var updatedPhrases = phrases
        updatedPhrases[index].notes = merged
        phrases = updatedPhrases
        persistPhrases()
    }
}
