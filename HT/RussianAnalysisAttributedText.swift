import SwiftUI
import AppKit

extension NSAttributedString.Key {
    static let russianGooglePayload = NSAttributedString.Key("HTRussianGooglePayload")
}

/// Area C renderer for the deterministic Russian grammar analyzer. Each row is
/// one token: surface form, lemma, the case the rules inferred, confidence, and
/// a clickable 🔍 that sends the word plus the whole sentence to Google AI.
enum RussianAnalysisAttributedText {

    static func make(
        words: [RussianWordAnalysis],
        fontSize: CGFloat,
        availableWidth: CGFloat,
        highlightedWordIndex: Int? = nil
    ) -> NSAttributedString {
        let output = NSMutableAttributedString()
        let mainStyle = paragraphStyle(fontSize: fontSize, paragraphSpacing: 3)
        let subStyle = paragraphStyle(fontSize: fontSize, paragraphSpacing: 4)

        for (wordIndex, word) in words.enumerated() {
            let blockStart = output.length
            appendWord(
                word,
                fontSize: fontSize,
                mainStyle: mainStyle,
                subStyle: subStyle,
                to: output
            )
            if wordIndex == highlightedWordIndex {
                let blockRange = NSRange(location: blockStart, length: output.length - blockStart)
                ChunkStepHighlight.apply(
                    to: output,
                    range: ChunkStepHighlight.firstLineRange(in: output, blockRange: blockRange)
                )
            }
        }

        return output
    }

    private static func appendWord(
        _ word: RussianWordAnalysis,
        fontSize: CGFloat,
        mainStyle: NSParagraphStyle,
        subStyle: NSParagraphStyle,
        to output: NSMutableAttributedString
    ) {
        let caseName = word.guess.map { guess in
            guess.cases.map(\.englishName).joined(separator: " / ")
        }
        output.append(
            attributed(
                word.surface,
                color: .systemTeal,
                fontSize: fontSize,
                weight: .medium,
                paragraphStyle: mainStyle,
                russianAnchor: (word.surface, word.lemma, word.wordClass.rawValue, caseName)
            )
        )

        if let speaker = speakerAction(
            text: word.surface,
            fontSize: fontSize,
            paragraphStyle: mainStyle
        ) {
            output.append(attributed(" ", color: .labelColor, fontSize: fontSize, paragraphStyle: mainStyle))
            output.append(speaker)
        }

        output.append(tab(fontSize: fontSize, paragraphStyle: mainStyle))

        let summary = summaryText(for: word)
        output.append(
            attributed(
                summary,
                color: .labelColor,
                fontSize: fontSize * 0.85,
                paragraphStyle: mainStyle
            )
        )

        if let action = googleAction(for: word, fontSize: fontSize, paragraphStyle: mainStyle) {
            output.append(action)
        }

        output.append(newline(fontSize: fontSize, paragraphStyle: mainStyle))

        if let detail = detailText(for: word) {
            output.append(
                attributed(
                    "    " + detail,
                    color: .tertiaryLabelColor,
                    fontSize: max(9, fontSize * 0.72),
                    paragraphStyle: subStyle
                )
            )
            output.append(newline(fontSize: fontSize, paragraphStyle: subStyle))
        }
    }

    private static func summaryText(for word: RussianWordAnalysis) -> String {
        // A preposition row has no case of its own; its note is the useful part.
        if word.wordClass == .preposition {
            return word.note ?? "preposition"
        }

        var parts: [String] = [word.wordClass.englishName]

        if let lemma = word.lemma,
           lemma.lowercased() != word.surface.lowercased() {
            parts.append("lemma \(lemma)")
        }
        if let preposition = word.preposition {
            parts.append("after \(preposition)")
        }
        if let guess = word.guess {
            parts.append(caseLabel(guess))
            let percent = Int((guess.confidence * 100).rounded())
            parts.append("\(percent)%")
        }

        return parts.joined(separator: " · ")
    }

    private static func detailText(for word: RussianWordAnalysis) -> String? {
        if let note = word.note, !note.isEmpty {
            // "verb: no nominal case" repeats the class already shown on the row.
            if note == "\(word.wordClass.englishName): no nominal case" {
                return nil
            }
            return note
        }
        if let evidence = word.guess?.evidence, !evidence.isEmpty {
            return evidence.joined(separator: " · ")
        }
        return nil
    }

    private static func caseLabel(_ guess: RussianCaseGuess) -> String {
        guess.cases
            .map { "\($0.englishName) (\($0.russianName))" }
            .joined(separator: " / ")
    }

    private static func googleAction(
        for word: RussianWordAnalysis,
        fontSize: CGFloat,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString? {
        let trimmed = word.surface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let caseName = word.guess.map { guess in
            guess.cases.map(\.englishName).joined(separator: " / ")
        }
        let payload = (word: trimmed, lemma: word.lemma, caseName: caseName)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: max(9, fontSize - 4)),
            .russianGooglePayload: payload,
            .paragraphStyle: paragraphStyle,
            .foregroundColor: NSColor.controlAccentColor
        ]
        return NSAttributedString(string: "  🔍", attributes: attributes)
    }

    private static func speakerAction(
        text: String,
        fontSize: CGFloat,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString? {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let payload = (text: text, lang: "ru")
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: max(9, fontSize - 4)),
            .speechPayload: payload,
            .paragraphStyle: paragraphStyle,
            .foregroundColor: NSColor.controlAccentColor
        ]
        return NSAttributedString(string: "🔊", attributes: attributes)
    }

    private static func paragraphStyle(
        fontSize: CGFloat,
        paragraphSpacing: CGFloat
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.tabStops = [
            NSTextTab(textAlignment: .left, location: max(50, fontSize * 3.8))
        ]
        style.paragraphSpacing = paragraphSpacing
        style.lineBreakMode = .byClipping
        style.lineHeightMultiple = 1.0
        return style
    }

    private static func attributed(
        _ string: String,
        color: NSColor,
        fontSize: CGFloat,
        weight: NSFont.Weight = .regular,
        paragraphStyle: NSParagraphStyle,
        russianAnchor: (surface: String, lemma: String?, wordClass: String, caseName: String?)? = nil
    ) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: weight),
            .foregroundColor: color,
            .paragraphStyle: paragraphStyle
        ]
        if let russianAnchor {
            attributes[.russianExplorerAnchor] = russianAnchor
        }
        return NSAttributedString(string: string, attributes: attributes)
    }

    private static func tab(
        fontSize: CGFloat,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString {
        attributed("\t", color: .labelColor, fontSize: fontSize, paragraphStyle: paragraphStyle)
    }

    private static func newline(
        fontSize: CGFloat,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString {
        attributed("\n", color: .labelColor, fontSize: fontSize, paragraphStyle: paragraphStyle)
    }
}
