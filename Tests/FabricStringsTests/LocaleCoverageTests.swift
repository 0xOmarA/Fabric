import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

import FabricStrings

/// Every shipped language formats every key (ES 1.8.13, C104, I18N-10).
@Suite(.scratchDirectory)
struct LocaleCoverageTests {
    /// A language under test: its code and the text of each key it translates.
    struct TestLocale: Sendable {
        /// The language code of the `.lproj` folder.
        let code: String
        /// Translated template text by key.
        let table: [String: String]
    }

    /// What one language produced for every key, beside what plain substitution produces for the same text.
    struct Outcome {
        /// The language checked.
        let locale: TestLocale
        /// The resolver's output for every key, isolates removed.
        let rendered: [String: String]
        /// The substituted output for every key from the same templates.
        let expected: [String: String]
        /// The translations the resolver refused.
        let rejections: [L10nRejection]
    }

    /// The template text spelled by `segments`, with literal percent signs doubled.
    private static func spelled(_ segments: [L10nSegment]) -> String {
        segments.map { segment in
            switch segment {
            case .literal(let text):
                text.replacingOccurrences(of: "%", with: "%%")
            case .placeholder(let placeholder):
                switch placeholder.kind {
                case .text: "%\(placeholder.position.rawValue)$@"
                case .integer: "%\(placeholder.position.rawValue)$d"
                }
            }
        }.joined()
    }

    /// A pseudo-locale made from the base: accented vowels and every key's segments in reverse order, which
    /// stretches strings and reorders every placeholder the way a right-to-left language would.
    private static func pseudoLocale() -> TestLocale {
        let accents: [Character: Character] = ["a": "á", "e": "é", "i": "í", "o": "ö", "u": "ü"]
        let table = Dictionary(
            uniqueKeysWithValues: L10nKey.allCases.map { key in
                (key.rawValue, String(spelled(key.base.segments.reversed()).map { accents[$0] ?? $0 }))
            })
        return TestLocale(code: "qps", table: table)
    }

    /// The tables of every `Localization/<lang>.lproj/Localizable.strings` in the repository.
    private static func shippedLocales() throws -> [TestLocale] {
        let root = StringsFixtures.repositoryRoot.appending(path: "Localization", directoryHint: .isDirectory)
        return try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "lproj" }
            .map { folder in
                TestLocale(
                    code: folder.deletingPathExtension().lastPathComponent,
                    table: try L10nTable.contents(of: folder.appending(path: "Localizable.strings")))
            }
    }

    /// What `text` becomes with the sample arguments of `key`, by plain search and replace.
    ///
    /// Weaker oracle: the platform's own positional formatter is variadic and unsafe, which the build forbids,
    /// so this replaces each `%N$@` and `%N$d` by plain substitution, which is exact only because the sample
    /// arguments contain no percent sign.
    private static func substitutedRendering(of text: String, key: L10nKey) -> String {
        let arguments = StringsFixtures.sampleArguments(for: key).map { argument -> String in
            switch argument {
            case .user(let user): user.revealForDisplay()
            case .plain(let plain): plain
            case .integer(let value): String(value)
            }
        }
        let escapedPercent = "\u{E000}"
        let slots = arguments.enumerated().reduce(text.replacingOccurrences(of: "%%", with: escapedPercent)) {
            $0.replacingOccurrences(of: "%\($1.offset + 1)$@", with: $1.element)
                .replacingOccurrences(of: "%\($1.offset + 1)$d", with: $1.element)
        }
        return slots.replacingOccurrences(of: escapedPercent, with: "%")
    }

    /// The outcome of formatting every key through `resolver`, which was built from `locale`.
    private static func outcome(of locale: TestLocale, through resolver: L10nResolver) -> Outcome {
        Outcome(
            locale: locale,
            rendered: Dictionary(
                uniqueKeysWithValues: L10nKey.allCases.map { key in
                    let text = resolver.render(key, arguments: StringsFixtures.sampleArguments(for: key))
                    return (key.rawValue, StringsFixtures.withoutIsolates(text))
                }),
            expected: Dictionary(
                uniqueKeysWithValues: L10nKey.allCases.map { key in
                    let text = locale.table[key.rawValue] ?? spelled(key.base.segments)
                    return (key.rawValue, substitutedRendering(of: text, key: key))
                }),
            rejections: resolver.rejections)
    }

    /// C104: in every shipped language and in a pseudo-locale that reorders every placeholder, every key
    /// formats with its translation, has matching placeholders, and gives what plain substitution gives for the same
    /// text, with no rejected translation anywhere.
    @Test func everyLocaleFormatsEveryKeyWithMatchingPlaceholders() throws {
        // Arrange
        let directory = try TestScratch.newFolder(named: "strings")
        let pseudo = Self.pseudoLocale()
        let bundle = try StringsFixtures.bundle(
            in: directory, tables: [pseudo.code: StringsFixtures.stringsFileText(pseudo.table)])
        let shipped = try Self.shippedLocales()

        // Act
        let outcomes =
            shipped.map { Self.outcome(of: $0, through: L10nResolver(translations: $0.table)) }
            + [Self.outcome(of: pseudo, through: L10nResolver(bundle: bundle, preferredLanguages: [pseudo.code]))]

        // Assert
        #expect(outcomes.map(\.locale.code) == shipped.map(\.code) + [pseudo.code])
        for outcome in outcomes {
            #expect(outcome.rendered == outcome.expected)
            #expect(outcome.rejections == [])
            #expect(outcome.rendered.values.allSatisfy { !$0.isEmpty })
        }
    }

    /// The pseudo-locale really differs from the base, so the test above is not comparing the base with
    /// itself.
    @Test func pseudoLocaleReordersAndAccentsTheBaseStrings() {
        // Arrange
        let resolver = L10nResolver(translations: Self.pseudoLocale().table)

        // Act
        let text = L10n.roomSummary(room: UserText("Ops"), count: 4, resolver: resolver)

        // Assert
        #expect(text == "4: \(StringsFixtures.isolated("Ops"))Néw mésságés ín ")
    }

    /// The Apple parser, the Ruby generator and the Swift template parser agree on the base file: the same
    /// keys, and for each key the template parsed from the file's text is the generated base template.
    @Test func baseStringsFileAgreesWithTheGeneratedKeys() throws {
        // Arrange
        let table = try L10nTable.contents(of: StringsFixtures.baseStrings)

        // Act
        let parsed = try table.mapValues { try L10nTemplate(parsing: $0) }

        // Assert
        #expect(Set(table.keys) == Set(L10nKey.allCases.map(\.rawValue)))
        #expect(L10nKey.allCases.allSatisfy { parsed[$0.rawValue] == $0.base })
    }
}
