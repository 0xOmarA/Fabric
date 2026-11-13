import FabricTestScratchTesting
import Foundation
import Testing

/// The agent role of the one executable reaches no app-only code (backbone G3, G8; PN 1.2.5): checked on the manifest's
/// evaluated target graph and on the dispatch file itself.
@Suite(.scratchDirectory)
struct AgentRoleManifestTests {
    /// The targets the agent role's closure must never contain (backbone G3).
    private static let appOnly: Set<String> = [
        "FabricPresentation", "FabricUI", "FabricTextLayout", "FabricMedia", "FabricCallMedia", "WebRTC", "FabricAppRole",
        "FabricTestHarness", "FabricTestDoubles", "FabricTestScratch", "FabricTestScratchTesting", "FabricTestTime",
        "FabricTestStore", "FabricTestServer",
    ]

    /// G3 on the evaluated manifest: the transitive closure of `FabricAgentRole` holds the runtime and the platform
    /// adapters and none of the UI, media, WebRTC, app-role or test-support targets.
    @Test func agentRoleClosureExcludesAppOnlyTargets() async throws {
        // Arrange
        let manifest = try await EvaluatedManifest.checkedIn()

        // Act
        let closure = manifest.closure(of: "FabricAgentRole")

        // Assert
        #expect(closure.contains("FabricRuntime"))
        #expect(closure.contains("FabricPlatform"))
        #expect(closure.isDisjoint(with: Self.appOnly))
        #expect(manifest.closure(of: "FabricAppRole").contains("FabricUI"))
    }

    /// L15 on the checked-in repository: `Sources/Fabric/` passes the rule, and the dispatch file names nothing but
    /// the two role libraries, `SuiteIsolation` (whose refusal of a test copy without its own data folder is the first
    /// statement), `LaunchRole`, the command line and the two role entry points.
    @Test func dispatcherReferencesOnlyRoleEntryPoints() async throws {
        // Arrange
        let dispatch = try String(contentsOf: Tooling.repositoryRoot.appending(path: "Sources/Fabric/main.swift"), encoding: .utf8)

        // Act
        let lint = try await Tooling.run(Tooling.script("lint.sh"), arguments: ["--root", Tooling.repositoryRoot.path(), "--rules", "L15"])
        let names = Self.capitalisedNames(in: dispatch)

        // Assert
        #expect(lint.status == 0)
        #expect(!lint.standardOutput.contains("L15"))
        #expect(names == ["AgentRole", "AppRole", "CommandLine", "FabricAgentRole", "FabricAppRole", "LaunchRole", "SuiteIsolation"])
        #expect(dispatch.split(separator: "\n").first { !$0.isEmpty && !$0.hasPrefix("import ") } == "SuiteIsolation.refuseUnlessIsolated()")
        #expect(dispatch.contains("case .agent: AgentRole.run()"))
        #expect(dispatch.contains("case .app: AppRole.run()"))
    }

    /// The capitalised identifiers of `source`, sorted and unique.
    private static func capitalisedNames(in source: String) -> [String] {
        let words = source.split { !($0.isLetter || $0.isNumber) }
        return Array(Set(words.filter { $0.first?.isUppercase ?? false }.map(String.init))).sorted()
    }
}
