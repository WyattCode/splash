import Foundation
import Testing

/// The translations in app/Localization, which the packaged app looks its words up in.
struct LocalizationTests {
    private static let folder = URL(filePath: #filePath)
        .deletingLastPathComponent().appending(path: "../../Localization").standardized

    /// A translation takes the values its English does, each of the same type: one more, one fewer
    /// or another type reads memory the string was not given.
    @Test func aTranslationTakesTheValuesItsEnglishDoes() throws {
        let file = Self.folder.appending(path: "zh-Hans.lproj/Localizable.strings")
        let strings = try #require(NSDictionary(contentsOf: file) as? [String: String])
        #expect(!strings.isEmpty)
        func values(_ text: String) -> [String] {
            text.matches(of: /%(?:\d+\$)?(@|lld|d|%)/).map { String($0.1) }.sorted()
        }
        for (english, chinese) in strings {
            #expect(values(english) == values(chinese), "\(english)")
        }
    }
}
