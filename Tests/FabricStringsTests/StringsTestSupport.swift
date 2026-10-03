import FabricCore
import Foundation

import FabricStrings

/// What a finished child process produced.
struct ChildResult: Sendable {
    /// Exit status of the process.
    let status: Int32
    /// Standard output and standard error together.
    let output: String
}

/// Failures of the helpers in this file.
enum StringsFixtureError: Error {
    /// A scratch file or folder could not be prepared.
    case scratchSetupFailed(String)
}

/// Locations, scratch folders and builders shared by the FabricStrings tests.
enum StringsFixtures {
    /// The repository root, derived from the location of this file.
    static let repositoryRoot: URL = URL(filePath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The base strings file the generator reads.
    static let baseStrings: URL = repositoryRoot.appending(path: "Localization/en.strings")

    /// The generator script.
    static let generator: URL = repositoryRoot.appending(path: "scripts/gen-strings.rb")

    /// The generated Swift file checked in under `Sources/FabricStrings/Generated`.
    static let generatedSwift: URL = repositoryRoot.appending(path: "Sources/FabricStrings/Generated/L10n.generated.swift")

    /// The system Ruby that runs the generator.
    static let ruby = URL(filePath: "/usr/bin/ruby")

    /// A new empty folder under the temporary directory; the caller removes it.
    static func scratchDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(
            path: "fabric-strings-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Arguments that fill every placeholder of `key`'s base template: user text for text slots and a
    /// number for integer slots, in position order.
    static func sampleArguments(for key: L10nKey) -> [L10nArgument] {
        key.base.placeholders
            .sorted { $0.position.rawValue < $1.position.rawValue }
            .map { placeholder in
                switch placeholder.kind {
                case .text: .user(UserText("Ada \(placeholder.position.rawValue)"))
                case .integer: .integer(7)
                }
            }
    }

    /// `text` as the formatter wraps text arguments.
    static func isolated(_ text: String) -> String {
        "\u{2068}\(text)\u{2069}"
    }

    /// `text` without the isolate controls the formatter adds, to compare with Foundation's output.
    static func withoutIsolates(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{2068}", with: "").replacingOccurrences(of: "\u{2069}", with: "")
    }

    /// The `.strings` file text of a table, with quotes, backslashes and line breaks escaped.
    static func stringsFileText(_ table: [String: String]) -> String {
        func quoted(_ text: String) -> String {
            let escaped = text
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
                .replacingOccurrences(of: "\n", with: "\\n")
            return "\"\(escaped)\""
        }
        return table.sorted { $0.key < $1.key }.map { "\(quoted($0.key)) = \(quoted($0.value));\n" }.joined()
    }

    /// A flat bundle in `directory` with one `<language>.lproj/Localizable.strings` per entry and the
    /// `Info.plist` the app declares: development region `en`, whose strings are compiled in, and the
    /// shipped languages as the localisations (ES 6.1).
    static func bundle(in directory: URL, tables: [String: String]) throws -> Bundle {
        let root = directory.appending(path: "Strings.bundle", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleDevelopmentRegion": "en",
            "CFBundleLocalizations": ["en"] + tables.keys.sorted(),
            "CFBundleIdentifier": "app.fabric.tests.strings",
        ]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: root.appending(path: "Info.plist"))
        for (language, contents) in tables {
            let folder = root.appending(path: "\(language).lproj", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try contents.write(
                to: folder.appending(path: "Localizable.strings"), atomically: true, encoding: .utf8)
        }
        guard let bundle = Bundle(url: root) else { throw StringsFixtureError.scratchSetupFailed(root.path()) }
        return bundle
    }

    /// Runs `executable` to completion and returns its exit status and combined output.
    static func run(_ executable: URL, arguments: [String]) throws -> ChildResult {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return ChildResult(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }

    /// Runs the generator on `input` writing `output`, with the given extra options.
    static func runGenerator(input: URL, output: URL, options: [String] = []) throws -> ChildResult {
        try run(
            ruby,
            arguments: [generator.path(), "--input", input.path(), "--output", output.path()] + options)
    }
}
