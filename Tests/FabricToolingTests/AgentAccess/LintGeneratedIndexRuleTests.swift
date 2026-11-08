import FabricTestScratchTesting
import Foundation
import Testing

/// Lint L38 (generated indexes; agent access 20.1 as AA-L8, BB 1.7): every lint run compares both checked-in indexes
/// with what their generators write, the production catalog's from the tool files and the generic tests' from the
/// scenario files, so a file added without regenerating is a finding naming the stale index.
@Suite(.scratchDirectory)
struct LintGeneratedIndexRuleTests {
    /// A root with one tool file and one scenario file, both indexes generated from them.
    private static func freshRoot() async throws -> LintRoot {
        let root = try LintRoot.make()
        try root.write("Sources/FabricAgentAccess/Tools/AlphaTool.swift", "enum AlphaTool: QueryTool {\n}\n")
        try root.write(
            "Tests/FabricSystemTests/AgentAccess/Tools/AlphaToolToolTests.swift",
            "struct AlphaToolToolTests {}\n\nextension AlphaToolToolTests: ToolCaseProvider {\n    static let toolCase = ToolCase(\"alpha_tool\")\n}\n")
        let catalog = try await Tooling.run(
            Tooling.script("generate-catalog-index.sh"), arguments: ["--source", root.url.appending(path: "Sources/FabricAgentAccess").path(percentEncoded: false)])
        let cases = try await Tooling.run(
            Tooling.script("generate-tool-case-index.sh"),
            arguments: ["--source", root.url.appending(path: "Tests/FabricSystemTests/AgentAccess").path(percentEncoded: false)])
        guard catalog.status == 0, cases.status == 0 else {
            throw LintGeneratedIndexFixtureFailure.generatorFailed(catalog.standardError + cases.standardError)
        }
        return root
    }

    /// Both indexes as their generators write them: no finding.
    @Test func freshIndexesAreClean() async throws {
        // Arrange
        let root = try await Self.freshRoot()

        // Act
        let result = try await root.lint(["--rules", "L38"])

        // Assert
        #expect(result.status == 0, "\(result.standardOutput)\(result.standardError)")
        #expect(result.standardOutput.isEmpty)
    }

    /// A tool file and a scenario file added after the indexes were written: one finding for each stale index, naming it
    /// and its generator.
    @Test func aFileAddedWithoutRegeneratingIsAFindingOfItsIndex() async throws {
        // Arrange
        let root = try await Self.freshRoot()
        try root.write("Sources/FabricAgentAccess/Tools/BetaTool.swift", "enum BetaTool: CommandTool {\n}\n")
        try root.write(
            "Tests/FabricSystemTests/AgentAccess/Framework/FixtureBetaToolTests.swift",
            "struct FixtureBetaToolTests: ToolCaseProvider {\n    static let toolCase = ToolCase(\"fixture_beta\")\n}\n")

        // Act
        let result = try await root.lint(["--rules", "L38"])

        // Assert
        #expect(result.status == 1)
        #expect(
            result.standardOutput == """
                L38 Sources/FabricAgentAccess/Catalog/Generated/ProductionCatalogIndex.swift:1: the generated index differs from what scripts/generate-catalog-index.sh writes from the tool, event-kind and resource files; run scripts/generate-catalog-index.sh (agent access 20.1, AA-L8)
                L38 Tests/FabricSystemTests/AgentAccess/Support/Generated/ToolCaseIndex.swift:1: the generated index differs from what scripts/generate-tool-case-index.sh writes from the scenario files; run scripts/generate-tool-case-index.sh (agent access 20.1, AA-L8)

                """)
    }

    /// A hand edit of the tool-case index alone (a provider removed) is a finding of that index only.
    @Test func aHandEditedToolCaseIndexIsAFinding() async throws {
        // Arrange
        let root = try await Self.freshRoot()
        let index = root.url.appending(path: "Tests/FabricSystemTests/AgentAccess/Support/Generated/ToolCaseIndex.swift")
        let edited = try String(contentsOf: index, encoding: .utf8).replacingOccurrences(of: "        AlphaToolToolTests.self,\n", with: "")
        try root.write("Tests/FabricSystemTests/AgentAccess/Support/Generated/ToolCaseIndex.swift", edited)

        // Act
        let result = try await root.lint(["--rules", "L38"])

        // Assert
        #expect(result.status == 1)
        #expect(result.standardOutput.hasPrefix("L38 Tests/FabricSystemTests/AgentAccess/Support/Generated/ToolCaseIndex.swift:1: "))
        #expect(!result.standardOutput.contains("ProductionCatalogIndex"))
    }
}

/// Why a fixture root could not be prepared.
enum LintGeneratedIndexFixtureFailure: Error {
    /// A generator failed with this standard error.
    case generatorFailed(String)
}
