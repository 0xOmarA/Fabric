import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Who can create a sealing key (EI 1.6, C6, attack R1-B8). Lint L5 scans every source file for a construction
/// outside its allowlist (`scripts/sealing-creator-allowlist.txt`), and its `bad-sealing-creator` fixture proves that
/// scan; this suite checks only what lint does not: the agent role's sources never name the type at all, and the
/// initialiser stays internal to FabricAccount, so no other target compiles a construction.
@Suite(.scratchDirectory)
struct SealingKeyCreatorConstructionTests {
    /// The agent role's sources name `SealingKeyCreator` nowhere in their code, and the creator's initialiser line
    /// carries no `package` or `public` modifier. The mention scan is shown to catch a planted construction and to
    /// pass over the type's name in comments and string literals, which are not code.
    @Test func agentCannotConstructSealingKeyCreator() throws {
        // Arrange
        let planted = try TestScratch.newFolder(named: "account")
        let plantedFolder = planted.appending(path: "Sources/FabricAgentRole", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plantedFolder, withIntermediateDirectories: true)
        try "let creator = SealingKeyCreator(custodian: custodian)\n"
            .write(to: plantedFolder.appending(path: "Planted.swift"), atomically: true, encoding: .utf8)
        try "/// Never a SealingKeyCreator here.\nlet note = \"SealingKeyCreator\" // SealingKeyCreator\n"
            .write(to: plantedFolder.appending(path: "Prose.swift"), atomically: true, encoding: .utf8)

        // Act
        let agentMentions = try AgentRoleSources.mentions(under: AgentRoleSources.root)
        let plantedMentions = try AgentRoleSources.mentions(under: planted)
        let initialiser = try AgentRoleSources.initialiserDeclaration(under: AgentRoleSources.root)

        // Assert
        #expect(agentMentions.isEmpty, "the agent role names SealingKeyCreator in: \(agentMentions)")
        #expect(plantedMentions == ["Planted.swift"])
        #expect(initialiser == "init(custodian: KeyCustodian) {")
    }
}

/// The two source reads the suite needs: the agent role's folder and the creator's own file.
enum AgentRoleSources {
    /// The repository root, derived from this file's location.
    static let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// The names of the Swift files in `root/Sources/FabricAgentRole` whose code (comments and string literals
    /// removed) names `SealingKeyCreator`, sorted. A file whose text does not name the type at all skips the stripping.
    static func mentions(under root: URL) throws -> [String] {
        let folder = root.appending(path: "Sources/FabricAgentRole", directoryHint: .isDirectory)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        return try files.filter { file in
            let text = try String(contentsOf: file, encoding: .utf8)
            return try text.contains("SealingKeyCreator") && code(of: text).contains("SealingKeyCreator")
        }.map(\.lastPathComponent).sorted()
    }

    /// The creator's initialiser line, trimmed.
    static func initialiserDeclaration(under root: URL) throws -> String {
        let file = root.appending(path: "Sources/FabricAccount/Keychain/SealingKeyCreator.swift")
        let text = try String(contentsOf: file, encoding: .utf8)
        let line = try code(of: text).split(separator: "\n").first { $0.contains("init(custodian:") } ?? ""
        return line.trimmingCharacters(in: .whitespaces)
    }

    /// `text` with `//` comments and the contents of string literals removed, so documentation that names the type
    /// is not a mention.
    private static func code(of text: String) throws -> String {
        let literal = try Regex(#""([^"\\]|\\.)*""#)
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            let withoutStrings = line.contains("\"") ? line.replacing(literal, with: "\"\"") : line
            return withoutStrings.firstRange(of: "//").map { String(withoutStrings[..<$0.lowerBound]) } ?? String(withoutStrings)
        }.joined(separator: "\n")
    }
}
