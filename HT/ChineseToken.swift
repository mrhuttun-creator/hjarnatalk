import Foundation

struct ChineseToken: Identifiable {
    let id = UUID()
    let text: String
    var pinyin: String?
    var translations: [String: String] = [:]
    var children: [ChineseToken] = []

    var translation: String? {
        return translations["en"] ?? translations.values.first
    }
}
