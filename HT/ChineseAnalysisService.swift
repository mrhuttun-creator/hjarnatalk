import Foundation
import NaturalLanguage

@MainActor
final class ChineseAnalysisService {

    static let shared = ChineseAnalysisService()

    private let translator = TranslatorService.shared
    private(set) var lastFailureDescription: String?

    /// Reused word tokenizer (service is @MainActor) to avoid reinitializing
    /// CoreNLP/ICU on every analysis pass during live dictation.
    private let wordTokenizer: NLTokenizer = {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(.simplifiedChinese)
        return tokenizer
    }()

    /// A locally-built token tree. `translation == nil` means the text still
    /// needs the translator; everything else is answered from built-in data.
    private struct TokenPlan {
        let text: String
        var translation: String?
        var children: [TokenPlan] = []
    }

    func analyse(
        _ text: String,
        targetLanguage: String,
        breakdownToCharacters: Bool = true
    ) async -> [ChineseToken] {
        lastFailureDescription = nil
        guard !text.isEmpty else { return [] }

        // Phase 1 — build the whole tree locally. No translation calls here.
        let plans = planWords(
            in: text,
            targetLanguage: targetLanguage,
            breakdownToCharacters: breakdownToCharacters
        )

        var pending: [String] = []
        collectPending(from: plans, into: &pending)

        var seen = Set<String>()
        let uniquePending = pending.filter { seen.insert($0).inserted }

        // Phase 2 — at most ONE on-device request for the whole phrase.
        var resolved: [String: String] = [:]
        if !uniquePending.isEmpty {
            do {
                let results = try await translator.translateBatch(
                    texts: uniquePending,
                    from: "zh",
                    to: targetLanguage
                )
                for (text, result) in zip(uniquePending, results) {
                    resolved[text] = result
                }
            } catch {
                lastFailureDescription = error.localizedDescription
            }
        }

        // Phase 3 — fill the tree. Missing values get a visible local fallback.
        return materialize(plans, resolved: resolved, targetLanguage: targetLanguage)
    }

    // MARK: - Local planning

    private func planWords(
        in text: String,
        targetLanguage: String,
        breakdownToCharacters: Bool
    ) -> [TokenPlan] {
        wordTokenizer.string = text

        var words: [String] = []
        wordTokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let word = String(text[range])
            if !word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                words.append(word)
            }
            return true
        }

        return words.map {
            planToken(text: $0, targetLanguage: targetLanguage, breakdownToCharacters: breakdownToCharacters)
        }
    }

    private func planToken(
        text: String,
        targetLanguage: String,
        breakdownToCharacters: Bool
    ) -> TokenPlan {
        let localTranslation: String?
        if targetLanguage == "pinyin" {
            localTranslation = text.pinyin
        } else {
            localTranslation = nil
        }

        return TokenPlan(
            text: text,
            translation: localTranslation,
            children: planChildren(
                of: text,
                targetLanguage: targetLanguage,
                breakdownToCharacters: breakdownToCharacters
            )
        )
    }

    private func planChildren(
        of text: String,
        targetLanguage: String,
        breakdownToCharacters: Bool
    ) -> [TokenPlan] {
        guard text.count > 1 else { return [] }

        // NLTokenizer(unit: .word) for simplified Chinese can emit overlapping
        // ranges that include the full compound string alongside sub-tokens.
        // Requiring every child to be strictly shorter than `text` guarantees
        // the recursion strictly descends and can never call itself on `text`.
        let parts = AppleChineseTokenizer.shared.tokenize(text)
            .filter { !$0.isEmpty && $0.count < text.count }

        let segments: [String]
        if breakdownToCharacters {
            segments = parts.count > 1 ? parts : text.map(String.init)
        } else {
            // Keep compound level; do not atomize into individual single characters unless requested.
            segments = parts
        }

        guard segments.count > 1 else { return [] }

        return segments.map {
            planToken(text: $0, targetLanguage: targetLanguage, breakdownToCharacters: breakdownToCharacters)
        }
    }

    private func collectPending(from plans: [TokenPlan], into texts: inout [String]) {
        for plan in plans {
            if plan.translation == nil {
                texts.append(plan.text)
            }
            collectPending(from: plan.children, into: &texts)
        }
    }

    private func materialize(
        _ plans: [TokenPlan],
        resolved: [String: String],
        targetLanguage: String
    ) -> [ChineseToken] {
        plans.map { plan in
            let value = plan.translation ?? resolved[plan.text] ?? "(translation failed)"
            var token = ChineseToken(
                text: plan.text,
                pinyin: plan.text.pinyin,
                translations: [targetLanguage: value]
            )
            token.children = materialize(plan.children, resolved: resolved, targetLanguage: targetLanguage)
            return token
        }
    }
}
