import Foundation
import Testing
@testable import Immich_Swipe_iOS

struct TranslationTests {
    /// A number formatted in the code (`\(count, format: .number)`) reaches the string as text, `%@`. A translation
    /// that asks for a number there, `%lld`, prints a memory address instead, and nothing warns about it.
    /// English isn't here: it's the language of the keys, so the app has no file for it.
    @Test(arguments: ["es", "fr"])
    func translationsTakeTheSameArgumentsAsTheirKeys(language: String) throws {
        let app = Bundle(for: SessionStore.self)
        let url = try #require(app.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: language))
        let strings = try #require(NSDictionary(contentsOf: url) as? [String: String])
        #expect(!strings.isEmpty)
        for (key, value) in strings {
            let expected = Self.arguments(in: key)
            // Keys that are names rather than the English text say nothing about arguments.
            for (position, type) in Self.arguments(in: value) where !expected.isEmpty {
                #expect(expected[position] == type, "\(language): \(key) → \(value)")
            }
        }
    }

    /// The type of each argument, by its position.
    private static func arguments(in format: String) -> [Int: String] {
        var found: [Int: String] = [:]
        var next = 1
        for match in format.replacing("%%", with: "").matches(of: /%(?:(\d+)\$)?(lld|@)/) {
            let position = match.1.flatMap { Int($0) } ?? next
            if match.1 == nil { next += 1 }
            found[position] = String(match.2)
        }
        return found
    }
}
