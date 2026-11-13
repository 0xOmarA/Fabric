import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The plural file `scripts/gen-strings.rb` reads beside the base strings (`Localization/en.stringsdict`, ES 1.8.13).
@Suite(.scratchDirectory)
struct StringsGeneratorPluralTests {
    /// One plural file the generator must refuse, and the reason it must name.
    struct MalformedPlurals: Sendable, CustomTestStringConvertible {
        /// What is wrong with the file.
        let name: String
        /// The text of the plural file.
        let contents: String
        /// The fragment of the diagnostic that names the reason.
        let reason: String

        /// The scenario, so a failing case names itself.
        var testDescription: String { name }
    }

    /// The base strings every case below pairs with: one entry with a user argument and a count.
    private static let strings = "/* Replies. */\n/* @args who:user, count:int */\n\"tally\" = \"%1$@ has %2$d replies\";\n"

    /// A plural file with one entry: `format` as its format key, `variable` as its variable, `forms` as the forms, and
    /// the spec and value types given.
    private static func plurals(
        key: String = "tally", format: String = "%2$#@count@", variable: String = "count", forms: [String: String],
        spec: String = "NSStringPluralRuleType", value: String = "d", extra: String = ""
    ) -> String {
        let formLines = forms.sorted { $0.key < $1.key }.map { "<key>\($0.key)</key><string>\($0.value)</string>" }
        return """
            <?xml version="1.0" encoding="UTF-8"?>
            <plist version="1.0"><dict><key>\(key)</key><dict>
            <key>NSStringLocalizedFormatKey</key><string>\(format)</string>\(extra)
            <key>\(variable)</key><dict>
            <key>NSStringFormatSpecTypeKey</key><string>\(spec)</string>
            <key>NSStringFormatValueTypeKey</key><string>\(value)</string>
            \(formLines.joined(separator: "\n"))
            </dict></dict></dict></plist>
            """
    }

    /// The forms of a sound entry, which each case spoils in one way.
    private static let sound = ["one": "%1$@ has %2$d reply", "other": "%1$@ has %2$d replies"]

    private static let malformed: [MalformedPlurals] = [
        MalformedPlurals(name: "not a property list", contents: "not a plist {", reason: "is not a property list"),
        MalformedPlurals(
            name: "key not in the strings file", contents: plurals(key: "missing", forms: sound),
            reason: "missing is not a key of the strings file"),
        MalformedPlurals(
            name: "text around the variable", contents: plurals(format: "%2$#@count@ in all", forms: sound),
            reason: "the format must be one plural variable"),
        MalformedPlurals(
            name: "variable over a text argument",
            contents: plurals(format: "%1$#@count@", forms: sound), reason: "argument 1 is not an int argument"),
        MalformedPlurals(
            name: "not a plural rule", contents: plurals(forms: sound, spec: "NSStringVariableWidthRuleType"),
            reason: "count is not a NSStringPluralRuleType"),
        MalformedPlurals(
            name: "value type other than d", contents: plurals(forms: sound, value: "lld"),
            reason: "must have the value type d"),
        MalformedPlurals(
            name: "a form English never uses", contents: plurals(forms: sound.merging(["few": "%1$@ has %2$d"]) { $1 }),
            reason: "a few form, which English never uses"),
        MalformedPlurals(
            name: "unknown form", contents: plurals(forms: sound.merging(["dual": "%1$@ has %2$d"]) { $1 }),
            reason: "unknown form dual"),
        MalformedPlurals(
            name: "no other form", contents: plurals(forms: ["one": "%1$@ has %2$d reply"]), reason: "there is no other form"),
        MalformedPlurals(
            name: "other form differs from the strings value",
            contents: plurals(forms: ["one": "%1$@ has %2$d reply", "other": "%1$@ has %2$d answers"]),
            reason: "the other form differs from the key's value in the strings file"),
        MalformedPlurals(
            name: "form leaves out an argument", contents: plurals(forms: sound.merging(["one": "one reply"]) { $1 }),
            reason: "tally one form: leaves out %1$@"),
        MalformedPlurals(
            name: "form uses an argument the key does not have",
            contents: plurals(forms: sound.merging(["one": "%1$@ has %2$d reply from %3$@"]) { $1 }),
            reason: "tally one form: %3$@ is not an argument of the key"),
        MalformedPlurals(
            name: "form with a C placeholder", contents: plurals(forms: sound.merging(["one": "%1$@ has %s"]) { $1 }),
            reason: "tally one form: tally: unsupported placeholder"),
        MalformedPlurals(
            name: "unexpected entry in the key",
            contents: plurals(forms: sound, extra: "<key>stray</key><string>x</string>"), reason: "tally: unexpected stray"),
    ]

    /// Writes the base strings and `plurals` as `en.strings` and `en.stringsdict` in a fresh folder; the input,
    /// plural file and output URLs.
    private static func inputs(plurals: String) throws -> (input: URL, plurals: URL, output: URL) {
        let directory = try TestScratch.newFolder(named: "strings")
        let input = directory.appending(path: "en.strings")
        let pluralsURL = directory.appending(path: "en.stringsdict")
        try strings.write(to: input, atomically: true, encoding: .utf8)
        try plurals.write(to: pluralsURL, atomically: true, encoding: .utf8)
        return (input, pluralsURL, directory.appending(path: "L10n.swift"))
    }

    /// Every spoiled plural file stops generation with a diagnostic that names the file and the reason, and no Swift
    /// file is written.
    @Test(arguments: malformed)
    func generatorRefusesMalformedPlurals(input malformed: MalformedPlurals) throws {
        // Arrange
        let files = try Self.inputs(plurals: malformed.contents)

        // Act
        let result = try StringsFixtures.runGenerator(input: files.input, output: files.output)

        // Assert
        #expect(result.status == 1)
        #expect(result.output.contains("gen-strings: \(files.plurals.path()): "))
        #expect(result.output.contains(malformed.reason), "\(result.output)")
        #expect(!FileManager.default.fileExists(atPath: files.output.path()))
    }

    /// The plural file beside the strings file gives the key its forms: the counting position, the zero form it lacks
    /// as nil and the one form as a template, which may leave out the count.
    @Test func generatorEmitsTheFormsOfTheSiblingPluralFile() throws {
        // Arrange
        let files = try Self.inputs(plurals: Self.plurals(forms: Self.sound.merging(["one": "%1$@ has a reply"]) { $1 }))

        // Act
        let result = try StringsFixtures.runGenerator(input: files.input, output: files.output)
        let swift = try String(contentsOf: files.output, encoding: .utf8)

        // Assert
        #expect(result.status == 0, "\(result.output)")
        #expect(swift.contains("    package var pluralForms: L10nPluralForms? {\n        switch self {\n        case .tally:"))
        #expect(swift.contains("                selector: .p2,\n                zero: nil,\n                one:\n"))
        #expect(swift.contains("                        .literal(\" has a reply\"),\n                    ]))"))
        #expect(swift.contains("        default:\n            nil\n        }"))
    }

    /// Without a plural file no key has forms, and `--plurals` names a file other than the sibling.
    @Test func pluralFileIsOptionalAndCanBeNamed() throws {
        // Arrange
        let files = try Self.inputs(plurals: Self.plurals(forms: Self.sound))
        let elsewhere = try TestScratch.newFolder(named: "plurals").appending(path: "forms.stringsdict")
        try FileManager.default.moveItem(at: files.plurals, to: elsewhere)
        let named = files.output.deletingLastPathComponent().appending(path: "Named.swift")

        // Act
        let without = try StringsFixtures.runGenerator(input: files.input, output: files.output)
        let withNamed = try StringsFixtures.runGenerator(
            input: files.input, output: named, options: ["--plurals", elsewhere.path()])

        // Assert
        #expect(without.status == 0)
        #expect(try String(contentsOf: files.output, encoding: .utf8).contains("    package var pluralForms: L10nPluralForms? {\n        nil\n    }"))
        #expect(withNamed.status == 0)
        #expect(try String(contentsOf: named, encoding: .utf8).contains("        case .tally:"))
    }
}
