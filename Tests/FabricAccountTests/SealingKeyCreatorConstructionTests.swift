import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Who can create a sealing key (EI 1.6, C6, attack R1-B8; the lint L5 allowlist rule for the creator).
@Suite(.scratchDirectory)
struct SealingKeyCreatorConstructionTests {
    /// `SealingKeyCreator` is constructed only in its own file and in the app's login flow (`Login/`): its
    /// initialiser is internal to FabricAccount, so no other target compiles a construction, and the source scan
    /// finds no construction anywhere else and no mention at all in the agent role's sources. The scanner itself
    /// is shown to catch a construction planted in an agent-role file.
    @Test func agentCannotConstructSealingKeyCreator() throws {
        // Arrange
        let root = RepositorySources.root
        let planted = try TestScratch.newFolder(named: "account")
        let plantedFile = planted.appending(path: "Sources/FabricAgentRole/Planted.swift")
        try FileManager.default.createDirectory(at: plantedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "let creator = SealingKeyCreator(custodian: custodian)\n".write(to: plantedFile, atomically: true, encoding: .utf8)

        // Act
        let constructions = try RepositorySources.constructions(under: root)
        let agentMentions = try RepositorySources.mentions(under: root, in: "Sources/FabricAgentRole")
        let initialiser = try RepositorySources.initialiserDeclaration(under: root)
        let plantedConstructions = try RepositorySources.constructions(under: planted)

        // Assert
        let allowed = constructions.filter { RepositorySources.isAllowed($0) }
        #expect(constructions == allowed, "constructions outside the allowlist: \(constructions)")
        #expect(constructions.contains("Sources/FabricAccount/Keychain/SealingKeyCreator.swift") == false)
        #expect(agentMentions.isEmpty)
        #expect(initialiser == "init(custodian: KeyCustodian) {")
        #expect(plantedConstructions == ["Sources/FabricAgentRole/Planted.swift"])
    }
}

/// A scan of the repository's Swift sources for constructions of `SealingKeyCreator`.
enum RepositorySources {
    /// The repository root, derived from this file's location.
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The files allowed to construct a creator: the app's login flow.
    static func isAllowed(_ path: String) -> Bool {
        path.hasPrefix("Sources/FabricAccount/Login/")
    }

    /// The repository-relative paths of the Swift files under `root/Sources` whose code (comments and string
    /// literals removed) constructs a `SealingKeyCreator`, apart from the type's own declaration.
    static func constructions(under root: URL) throws -> [String] {
        let pattern = try Regex(#"(^|[^A-Za-z0-9_])SealingKeyCreator\s*(\.\s*init)?\s*\("#)
        return try namingFiles(under: root).filter { file in
            try code(of: file.url).contains(pattern)
        }.map(\.path)
    }

    /// The paths under `folder` whose code names `SealingKeyCreator` at all.
    static func mentions(under root: URL, in folder: String) throws -> [String] {
        try namingFiles(under: root).filter { $0.path.hasPrefix(folder + "/") }.filter { file in
            try code(of: file.url).contains("SealingKeyCreator")
        }.map(\.path)
    }

    /// The creator's initialiser line, trimmed: it carries no `package` or `public` modifier.
    static func initialiserDeclaration(under root: URL) throws -> String {
        let file = root.appending(path: "Sources/FabricAccount/Keychain/SealingKeyCreator.swift")
        let line = try code(of: file).split(separator: "\n").first { $0.contains("init(custodian:") } ?? ""
        return line.trimmingCharacters(in: .whitespaces)
    }

    /// The Swift files under `root/Sources` whose bytes name `SealingKeyCreator` anywhere (code, comment or string):
    /// every file whose code could construct or mention one. Only these are decoded and pay for stripping comments and
    /// literals, which a regex over every line of every source file would spend seconds on; the byte search over the
    /// rest takes milliseconds.
    private static func namingFiles(under root: URL) throws -> [SourceFile] {
        let name = Data("SealingKeyCreator".utf8)
        return try swiftFiles(under: root).filter { file in
            try Data(contentsOf: file.url).range(of: name) != nil
        }
    }

    /// Every Swift file under `root/Sources`, with its repository-relative path.
    private static func swiftFiles(under root: URL) throws -> [SourceFile] {
        let sources = root.appending(path: "Sources", directoryHint: .isDirectory)
        guard let walker = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil) else {
            return []
        }
        let prefix = root.standardizedFileURL.path(percentEncoded: false)
        return walker.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.map { url in
            let full = url.standardizedFileURL.path(percentEncoded: false)
            return SourceFile(url: url, path: String(full.dropFirst(prefix.count)).trimmingPrefix("/").description)
        }.sorted { $0.path < $1.path }
    }

    /// A file's text with `//` comments and the contents of string literals removed, so documentation that
    /// names the type is not a construction.
    private static func code(of file: URL) throws -> String {
        let literal = try Regex(#""([^"\\]|\\.)*""#)
        return try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false)
            .map { line in
                let withoutStrings = line.replacing(literal, with: "\"\"")
                return withoutStrings.firstRange(of: "//").map { String(withoutStrings[..<$0.lowerBound]) } ?? String(withoutStrings)
            }
            .joined(separator: "\n")
    }
}

/// One scanned file.
struct SourceFile {
    /// Its location.
    let url: URL
    /// Its repository-relative path.
    let path: String
}
