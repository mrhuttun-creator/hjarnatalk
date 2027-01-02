import SwiftUI
import AppKit

extension NSAttributedString.Key {
    static let speechPayload = NSAttributedString.Key("HTSpeechPayload")
    static let hanziDriftAnchor = NSAttributedString.Key("HTHanziDriftAnchor")
    static let hanziDriftPinyin = NSAttributedString.Key("HTHanziDriftPinyin")
    static let googleSearchPayload = NSAttributedString.Key("HTGoogleSearchPayload")
    static let youtubeSearchPayload = NSAttributedString.Key("HTYoutubeSearchPayload")
    static let russianExplorerAnchor = NSAttributedString.Key("HTRussianExplorerAnchor")
    /// Radical/component/sound glyph in a `Structure:` line. Payload is
    /// (glyph, spoken): click speaks `spoken`, right-click looks up `glyph`.
    static let structureComponentPayload = NSAttributedString.Key("HTStructureComponentPayload")
    /// Marks the whole Area C row for the chunk currently spoken in HT Main
    /// chunk step mode, so the text view can also scroll it into view.
    static let chunkStepHighlight = NSAttributedString.Key("HTChunkStepHighlight")
}

/// Shared step-mode row highlight for Area C (Chinese and Russian renderers).
enum ChunkStepHighlight {
    static var backgroundColor: NSColor {
        NSColor.selectedTextBackgroundColor.withAlphaComponent(0.45)
    }

    static func apply(to output: NSMutableAttributedString, range: NSRange) {
        guard range.length > 0, NSMaxRange(range) <= output.length else { return }
        output.addAttribute(.backgroundColor, value: backgroundColor, range: range)
        output.addAttribute(.chunkStepHighlight, value: true, range: range)
    }

    /// Range of a token block's main line (through its first newline).
    /// Child rows and Structure lines below it stay unhighlighted, and the
    /// main line is a single-line rect for scrolling.
    static func firstLineRange(in output: NSAttributedString, blockRange: NSRange) -> NSRange {
        let nsString = output.string as NSString
        let newlineRange = nsString.range(of: "\n", range: blockRange)
        guard newlineRange.location != NSNotFound else { return blockRange }
        return NSRange(
            location: blockRange.location,
            length: NSMaxRange(newlineRange) - blockRange.location
        )
    }
}

enum ChineseAnalysisAttributedText {

    static func make(
        tokens: [ChineseToken],
        fontSize: CGFloat,
        selectedLanguages: Set<String>,
        showRadicals: Bool,
        availableWidth: CGFloat,
        highlightedTokenIndex: Int? = nil
    ) -> NSAttributedString {

        let output = NSMutableAttributedString()
        let mainParagraphStyle = createParagraphStyle(fontSize: fontSize, paragraphSpacing: 3, lineSpacing: 0)
        let subParagraphStyle = createParagraphStyle(fontSize: fontSize, paragraphSpacing: 1, lineSpacing: 0)

        var supportedOrder = ["pinyin", "en", "ru", "fi"]
        let languagesToDisplay = supportedOrder.filter { selectedLanguages.contains($0) }
        let activeLanguages = languagesToDisplay.isEmpty ? ["en"] : languagesToDisplay

        for (tokenIndex, token) in tokens.enumerated() {
            let blockStart = output.length
            appendTokenBlock(
                token,
                fontSize: fontSize,
                languages: activeLanguages,
                showRadicals: showRadicals,
                mainParagraphStyle: mainParagraphStyle,
                subParagraphStyle: subParagraphStyle,
                to: output
            )
            if tokenIndex == highlightedTokenIndex {
                let blockRange = NSRange(location: blockStart, length: output.length - blockStart)
                ChunkStepHighlight.apply(
                    to: output,
                    range: ChunkStepHighlight.firstLineRange(in: output, blockRange: blockRange)
                )
            }
        }

        // Final invariant: every run (including tabs, newlines, separators,
        // and any future helper) must carry an explicit adaptive foreground
        // colour so AppKit's default black can never appear in Dark Mode.
        ensureExplicitForegroundColors(in: output)

        return output
    }

    /// Fill in `NSColor.labelColor` for any run that lacks `.foregroundColor`.
    /// Dynamic system colours resolve against the view's dark appearance at
    /// draw time, unlike fixed blended colours.
    private static func ensureExplicitForegroundColors(
        in output: NSMutableAttributedString,
        fallback: NSColor = .labelColor
    ) {
        let fullRange = NSRange(location: 0, length: output.length)
        guard fullRange.length > 0 else { return }
        output.enumerateAttribute(.foregroundColor, in: fullRange) { value, range, _ in
            if value == nil {
                output.addAttribute(.foregroundColor, value: fallback, range: range)
            }
        }
    }

    private static func appendTokenBlock(
        _ token: ChineseToken,
        fontSize: CGFloat,
        languages: [String],
        showRadicals: Bool,
        mainParagraphStyle: NSParagraphStyle,
        subParagraphStyle: NSParagraphStyle,
        to output: NSMutableAttributedString
    ) {
        let paragraphStyle = mainParagraphStyle

        // 中文主词条与发音按钮 — distinct adaptive teal so clickable Hanzi
        // stay highlighted and readable in both Light and Dark mode.
        output.append(
            attributed(
                token.text,
                color: .systemTeal,
                fontSize: fontSize,
                weight: .medium,
                paragraphStyle: paragraphStyle,
                driftAnchor: token.text.containsChineseCharacters ? token.text : nil,
                driftPinyin: token.text.containsChineseCharacters ? (token.pinyin ?? token.text.pinyin) : nil,
                russianAnchor: Self.russianAnchorPayload(for: token.text)
            )
        )
        if let zhSpeaker = createSpeakerAction(text: token.text, langCode: "zh", fontSize: fontSize, paragraphStyle: paragraphStyle) {
            output.append(attributed(" ", color: .labelColor, fontSize: fontSize, paragraphStyle: paragraphStyle))
            output.append(zhSpeaker)
        }

        output.append(tab(fontSize: fontSize, paragraphStyle: paragraphStyle))

        // 内联翻译部分
        var translationParts: [NSAttributedString] = []
        for langCode in languages {
            let rawTranslation = translation(for: token, languageCode: langCode)
            let translationText = sanitizeTranslation(rawTranslation)
            let color = colorForLanguage(langCode)
            
            let partAttr = attributed(
                translationText,
                color: color,
                fontSize: fontSize * 0.85,
                paragraphStyle: paragraphStyle
            )
            
            let combinedPart = NSMutableAttributedString()
            combinedPart.append(partAttr)
            
            // 为俄语（ru）附加小喇叭图标
            if langCode.lowercased().hasPrefix("ru"), let speakerAttr = createSpeakerAction(text: rawTranslation, langCode: langCode, fontSize: fontSize * 0.85, paragraphStyle: paragraphStyle) {
                combinedPart.append(attributed(" ", color: .labelColor, fontSize: fontSize, paragraphStyle: paragraphStyle))
                combinedPart.append(speakerAttr)
            }
            
            translationParts.append(combinedPart)
        }

        for (idx, part) in translationParts.enumerated() {
            if idx > 0 {
                output.append(attributed(" | ", color: .tertiaryLabelColor, fontSize: fontSize * 0.8, paragraphStyle: paragraphStyle))
            }
            output.append(part)
        }

        if let googleSearch = createGoogleSearchAction(
            word: token.text,
            pinyin: token.pinyin ?? token.text.pinyin,
            fontSize: fontSize,
            paragraphStyle: paragraphStyle
        ) {
            output.append(googleSearch)
        }

        if let youtubeSearch = createYouTubeSearchAction(
            word: token.text,
            fontSize: fontSize,
            paragraphStyle: paragraphStyle
        ) {
            output.append(youtubeSearch)
        }

        output.append(newline(fontSize: fontSize, paragraphStyle: paragraphStyle))

        // Direct Area C structure line. Only single-token rows get their own
        // line; compound rows let their children show the individual radicals.
        if showRadicals,
           token.children.isEmpty,
           let structureLine = radicalStructureLine(for: token.text, fontSize: fontSize, paragraphStyle: paragraphStyle) {
            output.append(structureLine)
            output.append(newline(fontSize: fontSize, paragraphStyle: paragraphStyle))
        }

        // 子词条 / 拆解项
        for child in token.children {
            let childParagraphStyle = subParagraphStyle

            output.append(
                attributed(
                    "    ",
                    color: .systemTeal.withAlphaComponent(0.8),
                    fontSize: fontSize * 0.9,
                    paragraphStyle: childParagraphStyle
                )
            )
            output.append(
                attributed(
                    child.text,
                    color: .systemTeal.withAlphaComponent(0.8),
                    fontSize: fontSize * 0.9,
                    paragraphStyle: childParagraphStyle,
                    driftAnchor: child.text.containsChineseCharacters ? child.text : nil,
                    driftPinyin: child.text.containsChineseCharacters ? (child.pinyin ?? child.text.pinyin) : nil,
                    russianAnchor: Self.russianAnchorPayload(for: child.text)
                )
            )
            if let zhChildSpeaker = createSpeakerAction(text: child.text, langCode: "zh", fontSize: fontSize, paragraphStyle: childParagraphStyle) {
                output.append(attributed(" ", color: .labelColor, fontSize: fontSize, paragraphStyle: childParagraphStyle))
                output.append(zhChildSpeaker)
            }

            output.append(tab(fontSize: fontSize, paragraphStyle: childParagraphStyle))

            var childTranslationParts: [NSAttributedString] = []
            for langCode in languages {
                let rawChildTranslation = translation(for: child, languageCode: langCode)
                let childTranslationText = sanitizeTranslation(rawChildTranslation)
                // Use the dynamic color directly. `withAlphaComponent` on a
                // dynamic system colour resolves it immediately and freezes a
                // fixed black colour that is invisible on Area C's dark background.
                let color = colorForLanguage(langCode)
                
                let partAttr = attributed(
                    childTranslationText,
                    color: color,
                    fontSize: fontSize * 0.8,
                    paragraphStyle: childParagraphStyle
                )
                
                let combinedChildPart = NSMutableAttributedString()
                combinedChildPart.append(partAttr)
                
                if langCode.lowercased().hasPrefix("ru"), let speakerAttr = createSpeakerAction(text: rawChildTranslation, langCode: langCode, fontSize: fontSize * 0.8, paragraphStyle: childParagraphStyle) {
                    combinedChildPart.append(attributed(" ", color: .labelColor, fontSize: fontSize, paragraphStyle: childParagraphStyle))
                    combinedChildPart.append(speakerAttr)
                }
                
                childTranslationParts.append(combinedChildPart)
            }

            for (idx, part) in childTranslationParts.enumerated() {
                if idx > 0 {
                    output.append(attributed(" | ", color: .tertiaryLabelColor, fontSize: fontSize * 0.75, paragraphStyle: childParagraphStyle))
                }
                output.append(part)
            }

            if let googleSearch = createGoogleSearchAction(
                word: child.text,
                pinyin: child.pinyin ?? child.text.pinyin,
                fontSize: fontSize * 0.9,
                paragraphStyle: childParagraphStyle
            ) {
                output.append(googleSearch)
            }

            if let youtubeSearch = createYouTubeSearchAction(
                word: child.text,
                fontSize: fontSize * 0.9,
                paragraphStyle: childParagraphStyle
            ) {
                output.append(youtubeSearch)
            }

            output.append(newline(fontSize: fontSize, paragraphStyle: childParagraphStyle))

            if showRadicals,
               child.children.isEmpty,
               let structureLine = radicalStructureLine(for: child.text, fontSize: fontSize, paragraphStyle: childParagraphStyle) {
                output.append(structureLine)
                output.append(newline(fontSize: fontSize, paragraphStyle: childParagraphStyle))
            }
        }
    }

    /// Local-only radical line for Area C. No lookup, no translation, no network.
    private static func radicalStructureLine(
        for text: String,
        fontSize: CGFloat,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString? {
        let entries = text.compactMap { character -> ChineseRadicalEntry? in
            guard character.unicodeScalars.contains(where: {
                (0x3400...0x4DBF).contains($0.value) ||
                (0x4E00...0x9FFF).contains($0.value) ||
                (0x20000...0x2A6DF).contains($0.value)
            }) else { return nil }
            return ChineseRadicalService.entry(for: String(character))
        }
        guard !entries.isEmpty else { return nil }

        // Colour-coded segments: the character in adaptive teal, the radical
        // glyph and component glyphs in bright semibold label colour, and
        // labels, separators, and notes in adaptive secondary/tertiary label
        // colour — so `parts 一 + 丨 + 丶` parses at a glance and never falls
        // back to black on the dark background.
        let structureFontSize = max(9, fontSize * 0.72)
        let result = NSMutableAttributedString()
        result.append(attributed(
            "    Structure: ",
            color: .secondaryLabelColor,
            fontSize: structureFontSize,
            weight: .semibold,
            paragraphStyle: paragraphStyle
        ))

        for (entryIndex, entry) in entries.enumerated() {
            if entryIndex > 0 {
                result.append(attributed("  |  ", color: .tertiaryLabelColor, fontSize: structureFontSize, paragraphStyle: paragraphStyle))
            }

            result.append(attributed(
                entry.character,
                color: .systemTeal,
                fontSize: structureFontSize,
                weight: .medium,
                paragraphStyle: paragraphStyle
            ))
            result.append(attributed(" · radical ", color: .tertiaryLabelColor, fontSize: structureFontSize, paragraphStyle: paragraphStyle))
            result.append(attributed(
                entry.radical,
                color: .labelColor,
                fontSize: structureFontSize,
                weight: .semibold,
                paragraphStyle: paragraphStyle,
                structureComponent: (glyph: entry.radical, spoken: ChineseRadicalService.spokenForm(for: entry.radical))
            ))
            if !entry.radicalMeaning.isEmpty {
                result.append(attributed(" (\(entry.radicalMeaning))", color: .secondaryLabelColor, fontSize: structureFontSize, paragraphStyle: paragraphStyle))
            }

            if !entry.components.isEmpty {
                result.append(attributed(" · parts ", color: .tertiaryLabelColor, fontSize: structureFontSize, paragraphStyle: paragraphStyle))
                for (componentIndex, component) in entry.components.enumerated() {
                    if componentIndex > 0 {
                        result.append(attributed(" + ", color: .tertiaryLabelColor, fontSize: structureFontSize, paragraphStyle: paragraphStyle))
                    }
                    result.append(attributed(
                        component,
                        color: .labelColor,
                        fontSize: structureFontSize,
                        weight: .medium,
                        paragraphStyle: paragraphStyle,
                        structureComponent: (glyph: component, spoken: ChineseRadicalService.spokenForm(for: component))
                    ))
                }
            }

            if let layout = entry.layout, !layout.isEmpty {
                result.append(attributed(" · layout ", color: .tertiaryLabelColor, fontSize: structureFontSize, paragraphStyle: paragraphStyle))
                result.append(attributed(layout, color: .secondaryLabelColor, fontSize: structureFontSize, paragraphStyle: paragraphStyle))
            }
            if let phonetic = entry.phonetic, !phonetic.isEmpty {
                result.append(attributed(" · sound ", color: .tertiaryLabelColor, fontSize: structureFontSize, paragraphStyle: paragraphStyle))
                result.append(attributed(
                    phonetic,
                    color: .secondaryLabelColor,
                    fontSize: structureFontSize,
                    paragraphStyle: paragraphStyle,
                    structureComponent: (glyph: phonetic, spoken: ChineseRadicalService.spokenForm(for: phonetic))
                ))
            }
            if let note = entry.note, !note.isEmpty {
                let clipped = note.count > 80 ? String(note.prefix(77)) + "…" : note
                result.append(attributed(" · \(clipped)", color: .tertiaryLabelColor, fontSize: structureFontSize, paragraphStyle: paragraphStyle))
            }
        }

        ensureExplicitForegroundColors(in: result, fallback: .secondaryLabelColor)
        return result
    }

    /// A clickable magnifier at the end of a breakdown row. The payload is the
    /// word (and reading) so the text view can build the Google AI prompt when
    /// it is clicked, using that window's target language and Area A context.
    private static func createGoogleSearchAction(
        word: String,
        pinyin: String?,
        fontSize: CGFloat,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString? {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let payload = (word: trimmed, pinyin: pinyin)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: max(9, fontSize - 4)),
            .googleSearchPayload: payload,
            .paragraphStyle: paragraphStyle,
            .foregroundColor: NSColor.controlAccentColor
        ]
        return NSAttributedString(string: "  🔍", attributes: attributes)
    }

    /// A clickable play triangle right of the magnifier on a breakdown row.
    /// Searches YouTube for exactly this token's text — the meaningful
    /// chunk (什么, not the whole sentence) — so results are native videos
    /// about the word itself. Payload is the plain word string.
    private static func createYouTubeSearchAction(
        word: String,
        fontSize: CGFloat,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString? {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: max(9, fontSize - 4)),
            .youtubeSearchPayload: trimmed,
            .paragraphStyle: paragraphStyle,
            .foregroundColor: NSColor.controlAccentColor
        ]
        return NSAttributedString(string: " ▶️", attributes: attributes)
    }

    private static func createSpeakerAction(
        text: String,
        langCode: String,
        fontSize: CGFloat,
        paragraphStyle: NSParagraphStyle
    ) -> NSAttributedString? {
        let cleanLang = langCode.lowercased()
        // 仅允许中文（zh）和俄语（ru）显示小喇叭
        guard cleanLang.hasPrefix("zh") || cleanLang.hasPrefix("ru") else { return nil }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        
        let payload = (text: text, lang: String(cleanLang.prefix(2)))
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: max(9, fontSize - 4)),
            .speechPayload: payload,
            .paragraphStyle: paragraphStyle,
            .foregroundColor: NSColor.controlAccentColor
        ]
        return NSAttributedString(string: "🔊", attributes: attributes)
    }

    private static func sanitizeTranslation(_ text: String) -> String {
        text.replacingOccurrences(of: " ", with: "\u{00A0}")
    }

    private static func translation(for token: ChineseToken, languageCode: String) -> String {
        switch languageCode {
        case "pinyin": return token.pinyin ?? ""
        default: return token.translations[languageCode] ?? ""
        }
    }

    /// Adaptive, appearance-safe colours only. Avoid `blended(withFraction:)`
    /// on dynamic system colours: it resolves `.labelColor` in whatever
    /// appearance is current at creation time and can freeze a dark colour
    /// that becomes unreadable on Area C's dark background.
    private static func colorForLanguage(_ langCode: String) -> NSColor {
        switch langCode {
        case "pinyin": return .secondaryLabelColor
        case "en", "ru", "fi": return .labelColor
        default: return .labelColor
        }
    }

    private static func createParagraphStyle(
        fontSize: CGFloat,
        paragraphSpacing: CGFloat,
        lineSpacing: CGFloat
    ) -> NSParagraphStyle {
        let paragraphStyle = NSMutableParagraphStyle()
        let translationOffset = max(50, fontSize * 3.8)
        
        paragraphStyle.tabStops = [
            NSTextTab(textAlignment: .left, location: translationOffset)
        ]
        
        paragraphStyle.lineSpacing = lineSpacing
        paragraphStyle.paragraphSpacing = paragraphSpacing
        paragraphStyle.lineBreakMode = .byClipping
        paragraphStyle.lineHeightMultiple = 1.0

        return paragraphStyle
    }

    private static func attributed(
        _ string: String,
        color: NSColor,
        fontSize: CGFloat,
        weight: NSFont.Weight = .regular,
        paragraphStyle: NSParagraphStyle,
        driftAnchor: String? = nil,
        driftPinyin: String? = nil,
        russianAnchor: (surface: String, lemma: String?, wordClass: String, caseName: String?)? = nil,
        structureComponent: (glyph: String, spoken: String)? = nil
    ) -> NSAttributedString {
        var attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: weight),
            .foregroundColor: color,
            .paragraphStyle: paragraphStyle
        ]
        if let driftAnchor {
            attributes[.hanziDriftAnchor] = driftAnchor
        }
        if let driftPinyin {
            attributes[.hanziDriftPinyin] = driftPinyin
        }
        if let russianAnchor {
            attributes[.russianExplorerAnchor] = russianAnchor
        }
        if let structureComponent {
            attributes[.structureComponentPayload] = structureComponent
            // Chip background so glyphs read as clickable at a glance.
            attributes[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.10)
        }
        return NSAttributedString(string: string, attributes: attributes)
    }

    /// A Cyrillic token that surfaced inside a Chinese breakdown (a quoted
    /// Russian word, for example) should open the Russian Word Explorer, not
    /// the Hanzi Explorer. Han-containing tokens keep the Hanzi anchor.
    static func russianAnchorPayload(
        for text: String
    ) -> (surface: String, lemma: String?, wordClass: String, caseName: String?)? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty,
              clean.containsCyrillicCharacters,
              !clean.containsChineseCharacters else { return nil }
        let wordClass = RussianGrammarAnalyzer.classify(clean)
        return (clean, nil, wordClass.rawValue, nil)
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
