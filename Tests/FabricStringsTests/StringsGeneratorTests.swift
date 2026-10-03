import CryptoKit
import Foundation
import Testing

import FabricStrings

/// The checked-in generated file and `scripts/gen-strings.rb` (backbone G7, ES 1.8.13).
struct StringsGeneratorTests {
    /// One strings file the generator must refuse, and the reason it must name.
    struct MalformedInput: Sendable, CustomTestStringConvertible {
        /// What is wrong with the file.
        let name: String
        /// The text of the strings file.
        let contents: String
        /// The fragment of the diagnostic that names the reason.
        let reason: String

        /// The scenario, so a failing case names itself.
        var testDescription: String { name }
    }

    /// A strings file with one well-formed entry that each malformed case below spoils in one way.
    private static let malformed: [MalformedInput] = [
        MalformedInput(name: "no entries", contents: "/* only a comment */\n", reason: "has no entries"),
        MalformedInput(
            name: "duplicate key",
            contents: "/* One. */\n\"a\" = \"x\";\n/* Two. */\n\"a\" = \"y\";\n",
            reason: "duplicate key a"),
        MalformedInput(
            name: "key not lowerCamelCase", contents: "/* One. */\n\"Bad_key\" = \"x\";\n", reason: "not lowerCamelCase"),
        MalformedInput(
            name: "key reserved in Swift", contents: "/* One. */\n\"default\" = \"x\";\n", reason: "reserved in Swift"),
        MalformedInput(name: "no description", contents: "\"a\" = \"x\";\n", reason: "no description comment"),
        MalformedInput(
            name: "description detached by a blank line",
            contents: "/* One. */\n\n\"a\" = \"x\";\n",
            reason: "no description comment"),
        MalformedInput(
            name: "C placeholder", contents: "/* One. */\n/* @args n:user */\n\"a\" = \"%s\";\n", reason: "unsupported placeholder"),
        MalformedInput(
            name: "placeholder without position",
            contents: "/* One. */\n/* @args n:user */\n\"a\" = \"%@\";\n",
            reason: "unsupported placeholder"),
        MalformedInput(
            name: "placeholders without @args", contents: "/* One. */\n\"a\" = \"%1$@\";\n", reason: "no @args comment"),
        MalformedInput(
            name: "@args without placeholders",
            contents: "/* One. */\n/* @args n:user */\n\"a\" = \"x\";\n",
            reason: "@args comment but no placeholders"),
        MalformedInput(
            name: "too few arguments declared",
            contents: "/* One. */\n/* @args n:user */\n\"a\" = \"%1$@ %2$d\";\n",
            reason: "lists 1 arguments for 2 placeholders"),
        MalformedInput(
            name: "argument kind disagrees with the placeholder",
            contents: "/* One. */\n/* @args n:int */\n\"a\" = \"%1$@\";\n",
            reason: "argument n is int but position 1 is %@"),
        MalformedInput(
            name: "unknown argument kind",
            contents: "/* One. */\n/* @args n:date */\n\"a\" = \"%1$@\";\n",
            reason: "needs a kind of user, text or int"),
        MalformedInput(
            name: "position used as both kinds",
            contents: "/* One. */\n/* @args n:user */\n\"a\" = \"%1$@ %1$d\";\n",
            reason: "used as both"),
        MalformedInput(
            name: "positions with a gap",
            contents: "/* One. */\n/* @args n:user */\n\"a\" = \"%2$@\";\n",
            reason: "positions must be 1 through 1"),
        MalformedInput(
            name: "duplicate argument names",
            contents: "/* One. */\n/* @args n:user, n:int */\n\"a\" = \"%1$@ %2$d\";\n",
            reason: "used twice"),
        MalformedInput(
            name: "argument named like the resolver parameter",
            contents: "/* One. */\n/* @args resolver:user */\n\"a\" = \"%1$@\";\n",
            reason: "is reserved in Swift"),
        MalformedInput(name: "blank value", contents: "/* One. */\n\"a\" = \"  \";\n", reason: "renders as blank text"),
        MalformedInput(name: "unterminated string", contents: "/* One. */\n\"a\" = \"x;\n", reason: "unterminated string"),
        MalformedInput(
            name: "unsupported escape", contents: "/* One. */\n\"a\" = \"x\\q\";\n", reason: "unsupported escape"),
        MalformedInput(name: "missing semicolon", contents: "/* One. */\n\"a\" = \"x\"\n", reason: "expected \";\""),
    ]

    /// BB G7: the digest stamped into the generated file is the SHA-256 of the strings file as it is now, so
    /// editing the strings without running the generator fails.
    @Test func generatedStampMatchesTheBaseStringsFile() throws {
        // Arrange
        let contents = try Data(contentsOf: StringsFixtures.baseStrings)

        // Act
        let digest = SHA256.hash(data: contents).map { (($0 < 16 ? "0" : "") + String($0, radix: 16)) }.joined()

        // Assert
        #expect(digest == L10nStamp.baseDigest)
    }

    /// The checked-in generated file is byte for byte what the generator produces from the strings file.
    @Test func checkedInGeneratedFileIsWhatTheGeneratorProduces() throws {
        // Arrange
        let arguments = [StringsFixtures.generator.path(), "--check"]

        // Act
        let result = try StringsFixtures.run(StringsFixtures.ruby, arguments: arguments)

        // Assert
        #expect(result.status == 0)
        #expect(result.output == "")
    }

    /// `--check` fails with a message when the output file is stale and leaves it untouched.
    @Test func checkModeFailsOnAStaleOutputWithoutWritingIt() throws {
        // Arrange
        let directory = try StringsFixtures.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appending(path: "en.strings")
        let output = directory.appending(path: "L10n.swift")
        try "/* One. */\n\"a\" = \"x\";\n".write(to: input, atomically: true, encoding: .utf8)
        try "stale".write(to: output, atomically: true, encoding: .utf8)

        // Act
        let result = try StringsFixtures.runGenerator(input: input, output: output, options: ["--check"])

        // Assert
        #expect(result.status == 1)
        #expect(result.output.contains("is out of date"))
        #expect(try String(contentsOf: output, encoding: .utf8) == "stale")
    }

    /// Every spoiled entry stops generation with a diagnostic that names the file, the line and the reason,
    /// and no Swift file is written.
    @Test(arguments: malformed)
    func generatorRefusesMalformedStrings(input malformed: MalformedInput) throws {
        // Arrange
        let directory = try StringsFixtures.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appending(path: "en.strings")
        let output = directory.appending(path: "L10n.swift")
        try malformed.contents.write(to: input, atomically: true, encoding: .utf8)

        // Act
        let result = try StringsFixtures.runGenerator(input: input, output: output)

        // Assert
        #expect(result.status == 1)
        #expect(result.output.contains("gen-strings: \(input.path()):"))
        #expect(result.output.contains(malformed.reason))
        #expect(!FileManager.default.fileExists(atPath: output.path()))
    }

    /// Each kind of argument becomes its Swift type, labels and values follow the `@args` names in position
    /// order even when the template reorders them, and special characters survive into the Swift literal.
    @Test func generatorEmitsOneTypedFunctionPerKeyWithItsArgumentKinds() throws {
        // Arrange
        let directory = try StringsFixtures.scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appending(path: "en.strings")
        let output = directory.appending(path: "L10n.swift")
        let strings = """
            /* Tally of a person's files. */
            /* @args who:user, file:text, count:int */
            "tally" = "%3$d x \\"%2$@\\" for %1$@, 100%%\\n\\U2068";

            /* A fixed line. */
            "fixed" = "Fixed";
            """
        try strings.write(to: input, atomically: true, encoding: .utf8)

        // Act
        let result = try StringsFixtures.runGenerator(input: input, output: output)
        let swift = try String(contentsOf: output, encoding: .utf8)

        // Assert
        #expect(result.status == 0)
        #expect(
            swift.contains(
                "package static func tally(who: UserText, file: String, count: Int, resolver: L10nResolver = .main) -> String {"
            ))
        #expect(swift.contains("resolver.render(.tally, arguments: [.user(who), .plain(file), .integer(count)])"))
        #expect(swift.contains("package static func fixed(resolver: L10nResolver = .main) -> String {"))
        #expect(swift.contains("resolver.render(.fixed, arguments: [])"))
        #expect(swift.contains(".placeholder(L10nPlaceholder(position: .p3, kind: .integer)),"))
        #expect(swift.contains(".literal(\" x \\\"\"),"))
        #expect(swift.contains(".literal(\", 100%\\n\\u{2068}\"),"))
        #expect(swift.contains("/// Tally of a person's files."))
    }
}
