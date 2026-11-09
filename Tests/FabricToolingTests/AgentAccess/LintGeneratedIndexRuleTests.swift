import FabricTestScratchTesting
import Foundation
import Testing

/// Lint L38 (generated indexes; agent access 17.5, 20.1 as AA-L8, BB 1.7): every lint run compares both checked-in
/// indexes and the generic tests' generated suites with what their generators write, the production catalog's index
/// from the tool files and the generic tests' index and suites from the scenario and body files, so a file added
/// without regenerating, or a generated file edited by hand, is a finding naming the file.
@Suite(.scratchDirectory)
struct LintGeneratedIndexRuleTests {
    /// The generated suite of the body file `ArgumentsGeneric` over `AlphaToolToolTests`' cases.
    private static let suite = "Tests/FabricSystemTests/AgentAccess/Generic/Generated/ArgumentsGeneric/AlphaToolToolTestsArgumentsGenericTests.swift"

    /// The finding of a generated suite at `path`.
    private static func suiteFinding(_ path: String) -> String {
        "L38 \(path):1: the generated suite is stale, missing or edited by hand: it differs from what "
            + "scripts/generate-tool-case-index.sh writes from the body files and the scenario files; run "
            + "scripts/generate-tool-case-index.sh (agent access 17.5, 20.1, AA-L8)\n"
    }

    /// The body file `ArgumentsGeneric` with one body function, and a second when `second`.
    private static func body(second: Bool = false) -> String {
        "enum ArgumentsGeneric {\n    static func malformed(toolCase: ToolCase, era: MCPClientEra) async throws {}\n"
            + (second ? "    static func scoped(toolCase: ToolCase, era: MCPClientEra) async throws {}\n" : "") + "}\n"
    }

    /// A root with one tool file and one scenario file, both indexes generated from them, and with `body` the body file
    /// `ArgumentsGeneric` and its generated suite.
    private static func freshRoot(body: Bool = false) async throws -> LintRoot {
        let root = try LintRoot.make()
        try root.write("Sources/FabricAgentAccess/Tools/AlphaTool.swift", "enum AlphaTool: QueryTool {\n}\n")
        try root.write(
            "Tests/FabricSystemTests/AgentAccess/Tools/AlphaToolToolTests.swift",
            "struct AlphaToolToolTests {}\n\nextension AlphaToolToolTests: ToolCaseProvider {\n    static let toolCase = ToolCase(\"alpha_tool\")\n}\n")
        if body {
            try root.write("Tests/FabricSystemTests/AgentAccess/Generic/ArgumentsGeneric.swift", Self.body())
        }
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

    /// A body function added without regenerating leaves the generated suite stale: one finding, at that suite, and
    /// none at the index.
    @Test func aBodyFunctionAddedWithoutRegeneratingIsAFindingOfItsSuite() async throws {
        // Arrange
        let root = try await Self.freshRoot(body: true)
        let fresh = try await root.lint(["--rules", "L38"])
        try root.write("Tests/FabricSystemTests/AgentAccess/Generic/ArgumentsGeneric.swift", Self.body(second: true))

        // Act
        let result = try await root.lint(["--rules", "L38"])

        // Assert
        #expect(fresh.status == 0, "\(fresh.standardOutput)\(fresh.standardError)")
        #expect(result.status == 1)
        #expect(result.standardOutput == Self.suiteFinding(Self.suite))
    }

    /// A generated suite edited by hand (its `.genericCaseSlot` dropped) is a finding of that suite alone.
    @Test func aHandEditedGeneratedSuiteIsAFindingOfItsFile() async throws {
        // Arrange
        let root = try await Self.freshRoot(body: true)
        let text = try String(contentsOf: root.url.appending(path: Self.suite), encoding: .utf8)
        try root.write(Self.suite, text.replacingOccurrences(of: "@Suite(.scratchDirectory, .genericCaseSlot)\n", with: "@Suite(.scratchDirectory)\n"))

        // Act
        let result = try await root.lint(["--rules", "L38"])

        // Assert
        #expect(text.contains("@Suite(.scratchDirectory, .genericCaseSlot)\n"))
        #expect(result.status == 1)
        #expect(result.standardOutput == Self.suiteFinding(Self.suite))
    }

    /// A generated suite no body file and provider asks for (a removed scenario file's, left behind) is a finding of
    /// its own file.
    @Test func aGeneratedSuiteOfNoProviderIsAFinding() async throws {
        // Arrange
        let root = try await Self.freshRoot(body: true)
        let stray = "Tests/FabricSystemTests/AgentAccess/Generic/Generated/ArgumentsGeneric/GoneToolTestsArgumentsGenericTests.swift"
        try root.write(stray, "struct GoneToolTestsArgumentsGenericTests {}\n")

        // Act
        let result = try await root.lint(["--rules", "L38"])

        // Assert
        #expect(result.status == 1)
        #expect(result.standardOutput == Self.suiteFinding(stray))
    }
}

/// Why a fixture root could not be prepared.
enum LintGeneratedIndexFixtureFailure: Error {
    /// A generator failed with this standard error.
    case generatorFailed(String)
}
