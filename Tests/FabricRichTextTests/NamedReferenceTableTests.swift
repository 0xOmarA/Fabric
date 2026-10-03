import Foundation
import Testing

@testable import FabricRichText

/// The stamp test of the generated named-reference table (BB G7): the checked-in Swift equals what the
/// generator produces from the WHATWG table that Python ships (`html.entities.html5`), a third-party copy of
/// the standard's list.
struct NamedReferenceTableTests {
    /// The generator, kept here so the file and its source of truth live together.
    static let generator = #"""
        import html.entities

        entries = sorted(html.entities.html5.items())
        lines = [
            "// Generated from the WHATWG named character reference table (Python's html.entities.html5); do not edit.",
            "// NamedReferenceTableTests regenerates this file with the same script and fails on any difference (BB G7).",
            "",
            "/// The named character references of the WHATWG HTML standard, the table `CharacterReferences` decodes",
            "/// `&name;` with (ES 1.7.3, BB G7: generated Swift, no resources).",
            "enum NamedCharacterReferences {",
            "    /// Every reference name, with its `;` where the standard lists one, mapped to its replacement text. The",
            "    /// names without `;` are the legacy ones that also decode without it.",
            "    static let table: [String: String] = [",
        ]
        for name, value in entries:
            text = "".join("\\u{%X}" % ord(c) for c in value)
            lines.append('        "%s": "%s",' % (name, text))
        lines += [
            "    ]",
            "",
            "    /// The length of the longest name, `;` excluded.",
            "    static let longestName = %d" % max(len(n.rstrip(";")) for n, _ in entries),
            "",
            "    /// The length of the longest legacy name, which decodes without a `;`.",
            "    static let longestLegacyName = %d" % max(len(n) for n, _ in entries if not n.endswith(";")),
            "}",
            "",
        ]
        print("\n".join(lines), end="")
        """#

    /// Regenerating the table gives the checked-in file byte for byte.
    @Test func generatedTableMatchesTheWhatwgListPythonShips() throws {
        // Arrange
        let source = Self.repositoryRoot.appending(path: "Sources/FabricRichText/HTML/NamedCharacterReferences.swift")
        let checkedIn = try String(contentsOf: source, encoding: .utf8)

        // Act
        let generated = try Self.runPython(Self.generator)

        // Assert
        #expect(generated == checkedIn)
        #expect(NamedCharacterReferences.table.count == 2_231)
    }

    /// The repository root, three folders above this file.
    private static let repositoryRoot = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The Python of the test environment: `FABRIC_PYTHON`, or the nearest `.tools/venv/bin/python` above the
    /// repository (a worktree finds the main checkout's tools).
    private static var python: URL {
        if let configured = ProcessInfo.processInfo.environment["FABRIC_PYTHON"] {
            return URL(filePath: configured)
        }
        let candidates = sequence(first: repositoryRoot) { current in
            let parent = current.deletingLastPathComponent()
            return parent.path() == current.path() ? nil : parent
        }.map { $0.appending(path: ".tools/venv/bin/python") }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path()) } ?? URL(filePath: "/usr/bin/python3")
    }

    /// The standard output of `script`.
    private static func runPython(_ script: String) throws -> String {
        let process = Process()
        process.executableURL = python
        process.arguments = ["-c", script]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}
