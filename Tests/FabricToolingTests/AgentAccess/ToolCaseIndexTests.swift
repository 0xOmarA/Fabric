import FabricTestScratchTesting
import Foundation
import Testing

/// `scripts/generate-tool-case-index.sh` (agent access 17.4, 17.5): the generic tests' index and generated suites follow
/// the scenario files and the body files, so adding a tool's scenario file adds its cases, and adding a body file its
/// tests, with no other edit.
@Suite(.scratchDirectory)
struct ToolCaseIndexTests {
    /// The generated suites of the body `body` in `source`, by file name, sorted.
    private static func generatedSuites(of body: String, in source: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: source.appending(path: "Generic/Generated/\(body)").path(percentEncoded: false)).sorted()
    }

    /// The providers the index of `source` lists, in its order.
    private static func indexedProviders(in source: URL) throws -> [String] {
        let index = try String(contentsOf: source.appending(path: "Support/Generated/ToolCaseIndex.swift"), encoding: .utf8)
        let providers = index.components(separatedBy: "static let leakProbes")[0]
        return providers.matches(of: #/(?m)^        (\w+)\.self,$/#).map { String($0.output.1) }
    }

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
    /// declares (first and last in the sorted list, whatever scenario files the repository has between them); a suite
    /// that registers no `ToolCase`, a provider in a file not named `*ToolTests.swift` and a mention in a comment do
    /// not. Each body file of `Generic/`, the new `LaterGeneric.swift` too, gets one generated suite per indexed
    /// provider and no other: the new providers' suites take `<Provider>.toolCases` by name and run each body function
    /// (a body file's helper with other parameters is none), calling it with the case and era.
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
        try Self.write(
            "enum LaterGeneric {\n    static func laterHolds(\n        toolCase: ToolCase, era: MCPClientEra, test: String = #function\n    ) async throws {}\n\n"
                + "    static func helper(toolCase: ToolCase) {}\n}\n",
            named: "LaterGeneric.swift", in: "Generic", of: source)

        // Act
        let generated = try await Tooling.run(
            Tooling.script("generate-tool-case-index.sh"), arguments: ["--source", source.path(percentEncoded: false)])
        let index = try String(contentsOf: source.appending(path: "Support/Generated/ToolCaseIndex.swift"), encoding: .utf8)
        let providers = try Self.indexedProviders(in: source)
        let suites = try ["AnnotationsGeneric", "OperationStatusGeneric", "LaterGeneric"].map { try Self.generatedSuites(of: $0, in: source) }
        let alpha = try String(
            contentsOf: source.appending(path: "Generic/Generated/OperationStatusGeneric/AlphaProbeToolTestsOperationStatusGenericTests.swift"), encoding: .utf8)
        let zeta = try String(
            contentsOf: source.appending(path: "Generic/Generated/LaterGeneric/ZetaFixtureToolTestsLaterGenericTests.swift"), encoding: .utf8)

        // Assert
        #expect(generated.status == 0)
        #expect(providers.first == "AlphaProbeToolTests" && providers.last == "ZetaFixtureToolTests")
        #expect(suites == [
            providers.map { "\($0)AnnotationsGenericTests.swift" }, providers.map { "\($0)OperationStatusGenericTests.swift" },
            providers.map { "\($0)LaterGenericTests.swift" },
        ])
        #expect(alpha.contains("@Suite(.scratchDirectory, .genericCaseSlot)\nstruct AlphaProbeToolTestsOperationStatusGenericTests {\n"))
        #expect(alpha.contains(
            "    @Test(arguments: AlphaProbeToolTests.toolCases, [MCPClientEra.modern, .legacy])\n"
                + "    func operationStatusMatchesTheIntentWhileTheAppOwns(toolCase: ToolCase, era: MCPClientEra) async throws {\n"))
        #expect(alpha.contains("        try await OperationStatusGeneric.operationStatusMatchesTheIntentWhileTheAgentOwns(toolCase: toolCase, era: era)\n"))
        #expect(zeta.contains(
            "    @Test(arguments: ZetaFixtureToolTests.toolCases, [MCPClientEra.modern, .legacy])\n    func laterHolds(toolCase: ToolCase, era: MCPClientEra) async throws {\n"
                + "        // Arrange\n        // Act\n        // Assert\n        try await LaterGeneric.laterHolds(toolCase: toolCase, era: era)\n    }\n}\n"))
        #expect(zeta.components(separatedBy: "@Test").count == 2)
        #expect(index.contains("    static let providers: [any ToolCaseProvider.Type] = [\n        AlphaProbeToolTests.self,\n        CancelOperationToolTests.self,\n"))
        #expect(index.contains("        GetOperationToolTests.self,\n"))
        #expect(index.contains("        ZetaFixtureToolTests.self,\n    ]\n"))
        #expect(index.contains("    static let leakProbes: [any LeakProbeProvider.Type] = [\n        AlphaTallyProbe.self,\n"))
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

    /// An index and a generated suite that already hold the generated text are not rewritten: their modification dates
    /// stay where the test set them, so a scripts/test.sh run on an unchanged tree relinks nothing (the script runs
    /// before every build).
    @Test func regeneratingUnchangedScenarioFilesLeavesTheIndexUntouched() async throws {
        // Arrange
        let source = try Self.sourceCopy()
        let script = Tooling.script("generate-tool-case-index.sh")
        let first = try await Tooling.run(script, arguments: ["--source", source.path(percentEncoded: false)])
        let index = source.appending(path: "Support/Generated/ToolCaseIndex.swift")
        let suite = source.appending(path: "Generic/Generated/OperationStatusGeneric/SendMessageToolTestsOperationStatusGenericTests.swift")
        let stamp = Date(timeIntervalSince1970: 1_000_000_000)
        for file in [index, suite] {
            try FileManager.default.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path(percentEncoded: false))
        }

        // Act
        let second = try await Tooling.run(script, arguments: ["--source", source.path(percentEncoded: false)])
        let dates = try [index, suite].map { try FileManager.default.attributesOfItem(atPath: $0.path(percentEncoded: false))[.modificationDate] as? Date }

        // Assert
        #expect(first.status == 0)
        #expect(second.status == 0)
        #expect(dates == [stamp, stamp])
    }

    /// A removed scenario file takes its generated suites with it, one per body file, and leaves every other provider's.
    @Test func removingAScenarioFileRemovesItsGeneratedSuites() async throws {
        // Arrange
        let source = try Self.sourceCopy()
        let before = try Self.generatedSuites(of: "OperationStatusGeneric", in: source)
        try FileManager.default.removeItem(at: source.appending(path: "Tools/SendMessageToolTests.swift"))

        // Act
        let run = try await Tooling.run(
            Tooling.script("generate-tool-case-index.sh"), arguments: ["--source", source.path(percentEncoded: false)])
        let after = try ["AnnotationsGeneric", "OperationStatusGeneric"].map { try Self.generatedSuites(of: $0, in: source) }

        // Assert
        #expect(run.status == 0)
        #expect(before.contains("SendMessageToolTestsOperationStatusGenericTests.swift"))
        #expect(after[1] == before.filter { $0 != "SendMessageToolTestsOperationStatusGenericTests.swift" })
        #expect(after[0].count == after[1].count && !after[0].contains { $0.hasPrefix("SendMessageToolTests") })
    }

    /// A stale index is written through a temporary file of the run's own: another run's partial file in the folder
    /// (here planted under the name every run once shared) keeps its text, and nothing but the index and that file is
    /// left behind.
    @Test func aStaleToolCaseIndexIsWrittenThroughATemporaryFileOfItsOwn() async throws {
        // Arrange
        let source = try Self.sourceCopy()
        let generated = source.appending(path: "Support/Generated")
        let planted = generated.appending(path: "ToolCaseIndex.swift.partial")
        try "another run's partial index\n".write(to: planted, atomically: true, encoding: .utf8)
        try Self.write(
            "extension NewToolTests: ToolCaseProvider {\n    static let toolCase = ToolCase(\"new_tool\")\n}\n",
            named: "NewToolTests.swift", in: "Tools", of: source)

        // Act
        let run = try await Tooling.run(
            Tooling.script("generate-tool-case-index.sh"), arguments: ["--source", source.path(percentEncoded: false)])
        let left = try FileManager.default.contentsOfDirectory(atPath: generated.path(percentEncoded: false)).sorted()
        let plantedText = try String(contentsOf: planted, encoding: .utf8)
        let index = try String(contentsOf: generated.appending(path: "ToolCaseIndex.swift"), encoding: .utf8)

        // Assert
        #expect(run.status == 0)
        #expect(left == ["ToolCaseIndex.swift", "ToolCaseIndex.swift.partial"])
        #expect(plantedText == "another run's partial index\n")
        #expect(index.contains("        NewToolTests.self,\n"))
    }
}
