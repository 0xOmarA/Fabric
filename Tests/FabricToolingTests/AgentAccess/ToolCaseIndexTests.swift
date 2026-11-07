import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/generate-tool-case-index.sh` (agent access 17.4, 17.5): the generic tests' index follows the scenario
/// files, so adding a tool's scenario file adds its cases with no other edit.
@Suite(.scratchDirectory)
struct ToolCaseIndexTests {
    /// A copy of the repository's agent-access system tests, so regenerating never touches the checked-in index.
    private static func sourceCopy() throws -> URL {
        try Tooling.copyToScratch(Tooling.repositoryRoot.appending(path: "Tests/FabricSystemTests/AgentAccess"))
    }

    /// Writes `text` as `name` in `folder` of `source`, creating the folder.
    private static func write(_ text: String, named name: String, in folder: String, of source: URL) throws {
        let directory = source.appending(path: folder)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try text.write(to: directory.appending(path: name), atomically: true, encoding: .utf8)
    }

    /// A new tool's scenario file in `Tools/` and a fixture's in `Framework/` appear in the regenerated index with no
    /// other edit, sorted by type name among the framework tools' own files, and so does the leak probe a scenario file
    /// declares; a suite that registers no `ToolCase`, a provider in a file not named `*ToolTests.swift` and a mention
    /// in a comment do not.
    @Test func toolCaseIndexFollowsTheScenarioFiles() async throws {
        // Arrange
        let source = try Self.sourceCopy()
        try Self.write(
            "struct AlphaProbeToolTests {}\n\nextension AlphaProbeToolTests: ToolCaseProvider {\n    static let toolCase = ToolCase(\"alpha_probe\")\n}\n\n"
                + "enum AlphaTallyProbe: Sendable, LeakProbeProvider {\n}\n",
            named: "AlphaProbeToolTests.swift", in: "Tools", of: source)
        try Self.write(
            "struct ZetaFixtureToolTests: Sendable, ToolCaseProvider {\n}\n// extension OmegaToolTests: ToolCaseProvider\n",
            named: "ZetaFixtureToolTests.swift", in: "Framework", of: source)
        try Self.write("struct QuietToolTests {}\n", named: "QuietToolTests.swift", in: "Tools", of: source)
        try Self.write("extension StrayToolTests: ToolCaseProvider {}\n", named: "Stray.swift", in: "Tools", of: source)

        // Act
        let generated = try await Tooling.run(
            Tooling.script("generate-tool-case-index.sh"), arguments: ["--source", source.path(percentEncoded: false)])
        let index = try String(contentsOf: source.appending(path: "Support/Generated/ToolCaseIndex.swift"), encoding: .utf8)

        // Assert
        #expect(generated.status == 0)
        #expect(
            index.contains(
                "    static let providers: [any ToolCaseProvider.Type] = [\n        AlphaProbeToolTests.self,\n"
                    + "        CancelOperationToolTests.self,\n        GetOperationToolTests.self,\n        ZetaFixtureToolTests.self,\n    ]\n"))
        #expect(index.contains("    static let leakProbes: [any LeakProbeProvider.Type] = [\n        AlphaTallyProbe.self,\n    ]\n"))
        #expect(!index.contains("Quiet"))
        #expect(!index.contains("Stray"))
        #expect(!index.contains("Omega"))
    }

    /// `--check` passes on a fresh copy and fails, naming the file, once a scenario file is added without regenerating:
    /// lint L38's comparison.
    @Test func checkModeFailsWhenTheIndexIsStale() async throws {
        // Arrange
        let source = try Self.sourceCopy()
        let script = Tooling.script("generate-tool-case-index.sh")
        let fresh = try await Tooling.run(script, arguments: ["--source", source.path(percentEncoded: false), "--check"])
        try Self.write(
            "extension NewToolTests: ToolCaseProvider {\n    static let toolCase = ToolCase(\"new_tool\")\n}\n",
            named: "NewToolTests.swift", in: "Tools", of: source)

        // Act
        let stale = try await Tooling.run(script, arguments: ["--source", source.path(percentEncoded: false), "--check"])

        // Assert
        #expect(fresh.status == 0)
        #expect(stale.status == 1)
        #expect(stale.standardError.contains("ToolCaseIndex.swift differs from the scenario files"))
    }
}
