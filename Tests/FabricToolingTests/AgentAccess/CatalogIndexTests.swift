import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/generate-catalog-index.sh` (agent access 5.8): the production catalog's index follows the tool files, so a
/// tool's file is its whole registration.
@Suite(.scratchDirectory)
struct CatalogIndexTests {
    /// A copy of the repository's agent-access sources, so regenerating never touches the checked-in index.
    private static func sourceCopy() throws -> URL {
        try Tooling.copyToScratch(Tooling.repositoryRoot.appending(path: "Sources/FabricAgentAccess"))
    }

    /// A new tool file in `Tools/` appears in the regenerated index with no other edit, sorted by type name among the
    /// tools already there (the framework's `cancel_operation` and `get_operation` and the production tools), while a
    /// type in that folder that conforms to no tool protocol does not. The tool group ends where the event-kind group
    /// (`Events/Kinds/`) begins.
    @Test func catalogIndexFollowsTheToolFiles() async throws {
        // Arrange
        let source = try Self.sourceCopy()
        let checkedIn = try String(contentsOf: source.appending(path: "Catalog/Generated/ProductionCatalogIndex.swift"), encoding: .utf8)
        let existing = checkedIn.split(separator: "\n").compactMap { line -> String? in
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix(".tool("), text.hasSuffix(".self),") else {
                return nil
            }
            return String(text.dropFirst(".tool(".count).dropLast(".self),".count))
        }
        let expected = (existing + ["AlphaProbe", "ZetaProbe"]).sorted().map { "        .tool(\($0).self),\n" }.joined() + "        .eventKind("
        let tools = source.appending(path: "Tools")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        try "package enum ZetaProbe: QueryTool {\n}\n".write(to: tools.appending(path: "ZetaProbe.swift"), atomically: true, encoding: .utf8)
        try "package enum AlphaProbe: Sendable, CommandTool {\n}\npackage struct Helper: Sendable {}\n"
            .write(to: tools.appending(path: "AlphaProbe.swift"), atomically: true, encoding: .utf8)

        // Act
        let generated = try await Tooling.run(Tooling.script("generate-catalog-index.sh"), arguments: ["--source", source.path(percentEncoded: false)])
        let index = try String(contentsOf: source.appending(path: "Catalog/Generated/ProductionCatalogIndex.swift"), encoding: .utf8)

        // Assert
        #expect(generated.status == 0)
        #expect(existing.contains("CancelOperation") && existing.contains("GetOperation"))
        #expect(index.contains(expected))
        #expect(!index.contains("Helper"))
    }

    /// `--check` passes on the checked-in index and fails, naming the file, once a tool file is added without
    /// regenerating: lint L38's comparison.
    @Test func checkModeFailsWhenTheIndexIsStale() async throws {
        // Arrange
        let source = try Self.sourceCopy()
        let script = Tooling.script("generate-catalog-index.sh")
        let fresh = try await Tooling.run(script, arguments: ["--source", source.path(percentEncoded: false), "--check"])
        let tools = source.appending(path: "Tools")
        try FileManager.default.createDirectory(at: tools, withIntermediateDirectories: true)
        try "package enum NewTool: QueryTool {\n}\n".write(to: tools.appending(path: "NewTool.swift"), atomically: true, encoding: .utf8)

        // Act
        let stale = try await Tooling.run(script, arguments: ["--source", source.path(percentEncoded: false), "--check"])

        // Assert
        #expect(fresh.status == 0)
        #expect(stale.status == 1)
        #expect(stale.standardError.contains("ProductionCatalogIndex.swift differs from the tool files"))
    }

    /// An index that already holds the generated text is not rewritten: its modification date stays where the test
    /// set it, so a scripts/test.sh run on an unchanged tree recompiles nothing (the script runs before every build).
    @Test func regeneratingAnUnchangedTreeLeavesTheIndexUntouched() async throws {
        // Arrange
        let source = try Self.sourceCopy()
        let script = Tooling.script("generate-catalog-index.sh")
        let first = try await Tooling.run(script, arguments: ["--source", source.path(percentEncoded: false)])
        let index = source.appending(path: "Catalog/Generated/ProductionCatalogIndex.swift")
        let stamp = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: index.path(percentEncoded: false))

        // Act
        let second = try await Tooling.run(script, arguments: ["--source", source.path(percentEncoded: false)])
        let attributes = try FileManager.default.attributesOfItem(atPath: index.path(percentEncoded: false))

        // Assert
        #expect(first.status == 0)
        #expect(second.status == 0)
        #expect(attributes[.modificationDate] as? Date == stamp)
    }

    /// A stale index is written through a temporary file of the run's own: another run's partial file in the folder
    /// (here planted under the name every run once shared) keeps its text, and nothing but the index and that file is
    /// left behind.
    @Test func aStaleIndexIsWrittenThroughATemporaryFileOfItsOwn() async throws {
        // Arrange
        let source = try Self.sourceCopy()
        let generated = source.appending(path: "Catalog/Generated")
        let planted = generated.appending(path: "ProductionCatalogIndex.swift.partial")
        try "another run's partial index\n".write(to: planted, atomically: true, encoding: .utf8)
        try "package enum NewTool: QueryTool {\n}\n".write(to: source.appending(path: "Tools/NewTool.swift"), atomically: true, encoding: .utf8)

        // Act
        let run = try await Tooling.run(Tooling.script("generate-catalog-index.sh"), arguments: ["--source", source.path(percentEncoded: false)])
        let left = try FileManager.default.contentsOfDirectory(atPath: generated.path(percentEncoded: false)).sorted()
        let plantedText = try String(contentsOf: planted, encoding: .utf8)
        let index = try String(contentsOf: generated.appending(path: "ProductionCatalogIndex.swift"), encoding: .utf8)

        // Assert
        #expect(run.status == 0)
        #expect(left == ["ProductionCatalogIndex.swift", "ProductionCatalogIndex.swift.partial"])
        #expect(plantedText == "another run's partial index\n")
        #expect(index.contains("        .tool(NewTool.self),\n"))
    }
}
