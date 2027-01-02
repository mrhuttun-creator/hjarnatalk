//
//  AppleChineseTokenizer.swift
//  HT
//

import Foundation
import NaturalLanguage

final class AppleChineseTokenizer {

    static let shared = AppleChineseTokenizer()

    /// Reused across calls to avoid repeated CoreNLP/ICU initialization during
    /// live dictation. Guarded by `lock` because callers are not all isolated
    /// to the main actor.
    private let tokenizer: NLTokenizer = {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(.simplifiedChinese)
        return tokenizer
    }()
    private let lock = NSLock()

    private init() {}

    func tokenize(_ text: String) -> [String] {

        guard !text.isEmpty else {
            return []
        }

        lock.lock()
        defer { lock.unlock() }

        tokenizer.string = text

        var result: [String] = []

        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in

            let token = String(text[range])

            if !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append(token)
            }

            return true
        }

        return result
    }
}
