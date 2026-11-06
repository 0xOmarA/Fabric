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
    /// framework's own `cancel_operation` and `get_operation`, while a type in that folder that conforms to no tool
    /// protocol does not. The tool group ends where the event-kind group (`Events/Kinds/`) begins.
    @Test func catalogIndexFollowsTheToolFiles() async throws {
        // Arrange
        let source = try Self.sourceCopy()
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
        #expect(
            index.contains(
                "        .tool(AlphaProbe.self),\n        .tool(CancelOperation.self),\n        .tool(GetOperation.self),\n        .tool(ZetaProbe.self),\n        .eventKind("
            ))
        #expect(!index.contains("Helper"))
    }

    /// `--check` passes on the checked-in index and fails, naming the file, once a tool file is added without
    /// regenerating: lint AA-L8's comparison.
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

    /// The checked-in index is what the script writes from the repository's own tool files (lint AA-L8's catalog half).
    @Test func checkedInIndexMatchesTheToolFiles() async throws {
        // Arrange
        let script = Tooling.script("generate-catalog-index.sh")

        // Act
        let check = try await Tooling.run(script, arguments: ["--check"])

        // Assert
        #expect(check.status == 0, "\(check.standardError)")
    }
}
