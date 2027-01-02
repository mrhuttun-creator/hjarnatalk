//
//  String+Extensions.swift
//  HT
//
//  Created by Mikko Huttunen on 19.8.2026.
//

import Foundation
import SwiftUI

extension View {
    func pointingHandCursor() -> some View {
        self.onHover { inside in
            if inside {
                NSCursor.pointingHand.push()
            } else {
                NSCursor.pop()
            }
        }
    }
}

extension String {
    /// Converts embedded Arabic numbers to Chinese Hanzi characters (e.g. "18岁" -> "十八岁")
    var convertingDigitsToHanzi: String {
        let pattern = "\\d+"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return self }
        
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.numberStyle = .spellOut
        
        let nsString = self as NSString
        let matches = regex.matches(in: self, range: NSRange(location: 0, length: nsString.length))
        
        var result = self
        for match in matches.reversed() {
            let digitStr = nsString.substring(with: match.range)
            if let num = Int(digitStr), let hanzi = formatter.string(from: NSNumber(value: num)) {
                let range = Range(match.range, in: result)!
                result.replaceSubrange(range, with: hanzi)
            }
        }
        return result
    }
    
    /// Returns Pinyin string for Chinese characters
    var pinyin: String {
        let mutableString = NSMutableString(string: self) as CFMutableString
        CFStringTransform(mutableString, nil, kCFStringTransformMandarinLatin, false)
        return mutableString as String
    }

    /// Checks if the string contains any Chinese (CJK) ideographs
    var containsChineseCharacters: Bool {
        chineseCharacterCount > 0
    }

    /// Counts CJK ideographs. Counting, not mere containment, is what lets a
    /// Russian sentence quote a Chinese phrase without being reclassified as
    /// Chinese.
    var chineseCharacterCount: Int {
        self.unicodeScalars.reduce(into: 0) { count, scalar in
            if (0x4E00...0x9FFF).contains(scalar.value) ||   // CJK Unified Ideographs
                (0x3400...0x4DBF).contains(scalar.value) ||   // CJK Extension A
                (0x20000...0x2A6DF).contains(scalar.value) {  // CJK Extension B
                count += 1
            }
        }
    }

    var containsCyrillicCharacters: Bool {
        cyrillicCharacterCount > 0
    }

    var cyrillicCharacterCount: Int {
        self.unicodeScalars.reduce(into: 0) { count, scalar in
            if (0x0400...0x04FF).contains(scalar.value) {
                count += 1
            }
        }
    }

    /// Picks the script that dominates the text. Mixed-language input is
    /// normal (a Russian sentence quoting Chinese), so the larger count wins
    /// instead of "any Han character means Chinese". Ties keep the current
    /// selection when it is one of the two scripts.
    func dominantSourceLanguage(preferring fallback: String? = nil) -> String? {
        let han = chineseCharacterCount
        let cyrillic = cyrillicCharacterCount
        if han == 0 && cyrillic == 0 { return nil }
        if han > cyrillic { return "zh" }
        if cyrillic > han { return "ru" }
        if let fallback, fallback == "zh" || fallback == "ru" { return fallback }
        return "zh"
    }
}
