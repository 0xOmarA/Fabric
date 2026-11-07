import FabricTestScratchTesting
import Foundation
import Testing

/// Lint L31 to L37 (agent access 20.1's AA-L1 to AA-L7, BB 1.7; CR-W12-110), each run on a fixture root that holds one
/// compliant file and the violations the rule exists for: every violation is exactly one finding naming its file and
/// line, and the compliant files, comments and the folders the rule does not cover give none.
@Suite(.scratchDirectory)
struct LintAgentAccessRuleTests {
    /// The output lines of a lint run, sorted, so findings of a rule's scan and of its finish compare as a set.
    private static func lines(_ output: String) -> [String] {
        output.split(separator: "\n").map(String.init).sorted()
    }

    /// L31 (AA-L1): a tool without a scenario file, and a scenario file that never names its tool's wire name (outside
    /// a comment) and registers no `ToolCase`, are findings; a tool whose scenario file calls it and registers its case,
    /// and a type of the tools' folder that is no tool, are not.
    @Test func everyToolNeedsAScenarioFileThatCallsItAndRegistersItsCase() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write("Sources/FabricAgentAccess/Tools/AlphaTool.swift", "enum AlphaTool: QueryTool {\n    static let name: ToolName = \"alpha_tool\"\n}\n")
        try root.write(
            "Tests/FabricSystemTests/AgentAccess/Tools/AlphaToolToolTests.swift",
            "struct AlphaToolToolTests {\n    func call() { _ = \"alpha_tool\" }\n}\n\nextension AlphaToolToolTests: ToolCaseProvider {\n}\n")
        try root.write("Sources/FabricAgentAccess/Tools/BetaTool.swift", "struct Helper {}\n\npackage enum BetaTool: Sendable, CommandTool {\n    static let name: ToolName = \"beta_tool\"\n}\n")
        try root.write("Sources/FabricAgentAccess/Tools/GammaTool.swift", "enum GammaTool: PagedTool {\n    static let name: ToolName = \"gamma_tool\"\n}\n")
        try root.write(
            "Tests/FabricSystemTests/AgentAccess/Tools/GammaToolToolTests.swift", "// calls \"gamma_tool\"\nstruct GammaToolToolTests {\n    let other = \"other_tool\"\n}\n")

        // Act
        let result = try await root.lint(["--rules", "L31"])

        // Assert
        #expect(result.status == 1)
        #expect(
            Self.lines(result.standardOutput) == [
                "L31 Sources/FabricAgentAccess/Tools/BetaTool.swift:3: tool BetaTool has no scenario file Tests/FabricSystemTests/AgentAccess/Tools/BetaToolToolTests.swift (agent access 17.4, AA-L1)",
                "L31 Tests/FabricSystemTests/AgentAccess/Tools/GammaToolToolTests.swift:1: GammaToolToolTests never calls `gamma_tool` by its wire name (agent access 17.4, AA-L1)",
                "L31 Tests/FabricSystemTests/AgentAccess/Tools/GammaToolToolTests.swift:1: GammaToolToolTests registers no ToolCase (extension GammaToolToolTests: ToolCaseProvider; agent access 17.4, AA-L1)",
            ])
    }

    /// L31 (AA-L1) in a file that declares several tools: each tool's scenario file is checked against the wire name
    /// declared in that tool's own body or in an extension of it, never against another tool's or a nested type's, so
    /// a scenario file that calls only its neighbour's name is a finding and the others are not.
    @Test func eachToolOfAFileIsCheckedAgainstItsOwnWireName() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write(
            "Sources/FabricAgentAccess/Tools/Pairs.swift",
            """
            enum DeltaTool: QueryTool {
                struct Input {
                    static let name: ToolName = "delta_input"
                }

                static let name: ToolName = "delta_tool"
            }

            enum EpsilonTool: CommandTool {
            }

            extension EpsilonTool {
                static let name: ToolName = "epsilon_tool"
            }

            enum ZetaTool: PagedTool {
                static let name: ToolName = "zeta_tool"
            }

            """)
        for (suite, call) in [("DeltaToolToolTests", "delta_tool"), ("EpsilonToolToolTests", "epsilon_tool"), ("ZetaToolToolTests", "delta_tool")] {
            try root.write(
                "Tests/FabricSystemTests/AgentAccess/Tools/\(suite).swift",
                "struct \(suite) {\n    let call = \"\(call)\"\n}\n\nextension \(suite): ToolCaseProvider {\n}\n")
        }

        // Act
        let result = try await root.lint(["--rules", "L31"])

        // Assert
        #expect(result.status == 1)
        #expect(
            Self.lines(result.standardOutput) == [
                "L31 Tests/FabricSystemTests/AgentAccess/Tools/ZetaToolToolTests.swift:1: ZetaToolToolTests never calls `zeta_tool` by its wire name (agent access 17.4, AA-L1)"
            ])
    }

    /// L32 (AA-L2): a reveal in a tool body and a FabricAgentAccess file other than `Wire/TextValues.swift` on the reveal
    /// allowlist are findings; the edge text values' own entry, another target's entry and a reveal named in a comment
    /// are not.
    @Test func toolsNeverRevealAndOnlyTheEdgeTextValuesAreOnTheAllowlist() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write(
            "Sources/FabricAgentAccess/Tools/Leaky.swift", "enum Leaky {\n    // value.revealText()\n    static func run(_ value: UserText) -> String { value.revealText() }\n}\n")
        try root.write("Sources/FabricAgentAccess/Wire/TextValues.swift", "func encode(_ value: UserText) -> String { value.revealText() }\n")
        try root.write(
            "scripts/reveal-allowlist.txt",
            "Sources/FabricAgentAccess/Wire/TextValues.swift\nSources/FabricAgentAccess/Tools/Leaky.swift  # a tool\nSources/FabricMedia/Upload.swift\n")

        // Act
        let result = try await root.lint(["--rules", "L32"])

        // Assert
        #expect(result.status == 1)
        #expect(
            Self.lines(result.standardOutput) == [
                "L32 Sources/FabricAgentAccess/Tools/Leaky.swift:3: reveal or withSecretBytes in a tool body; user text leaves agent access only through Sources/FabricAgentAccess/Wire/TextValues.swift (agent access 13, AA-L2)",
                "L32 scripts/reveal-allowlist.txt:2: Sources/FabricAgentAccess/Tools/Leaky.swift may not reveal: Sources/FabricAgentAccess/Wire/TextValues.swift is the only FabricAgentAccess file on the reveal allowlist (agent access 13, AA-L2)",
            ])
    }

    /// L33 (AA-L3): a title of another type, a description built by code, an interpolated title and a description over
    /// 1,200 characters are findings, in a production tool and in a fixture; literal text on the declaration's line or
    /// the next is not.
    @Test func toolTextIsOneLiteralWithinItsLimit() async throws {
        // Arrange
        let root = try LintRoot.make()
        let long = String(repeating: "x", count: 1201)
        let fits = String(repeating: "y", count: 1200)
        try root.write(
            "Sources/FabricAgentAccess/Tools/Texts.swift",
            """
            enum GoodTool: QueryTool {
                static let title: StaticString = "Good"
                static let description: ToolDescription =
                    "Reads \\"things\\"."
            }
            enum BadTool: QueryTool {
                static let title: String = "Bad"
                static let description: ToolDescription = Self.make()
            }

            """)
        try root.write(
            "Sources/FabricAgentAccessFixtures/FixtureTexts.swift",
            """
            enum LongTool: QueryTool {
                static let title: StaticString = "Long \\(name)"
                static let description: ToolDescription = "\(long)"
            }
            enum FitTool: QueryTool {
                static let title: StaticString = "Fits"
                static let description: ToolDescription = "\(fits)"
            }

            """)

        // Act
        let result = try await root.lint(["--rules", "L33"])

        // Assert
        #expect(result.status == 1)
        #expect(
            Self.lines(result.standardOutput) == [
                "L33 Sources/FabricAgentAccess/Tools/Texts.swift:7: a tool's title is a StaticString, not String (agent access 5.3, AA-L3)",
                "L33 Sources/FabricAgentAccess/Tools/Texts.swift:8: a tool's description is one string literal Fabric wrote (agent access 5.3, AA-L3)",
                "L33 Sources/FabricAgentAccessFixtures/FixtureTexts.swift:2: a tool's title has no interpolation (agent access 5.3, AA-L3)",
                "L33 Sources/FabricAgentAccessFixtures/FixtureTexts.swift:3: a tool's description holds at most 1200 characters (this one 1201) (agent access 5.3, AA-L3)",
            ])
    }

    /// L34 (AA-L4): a system test that imports FabricAgentAccess and names a FabricAgentAccess type that is no
    /// descriptor, or imports it `@testable`, is a finding; the descriptor types, a file that does not import the
    /// target and a test outside the agent-access folder are not.
    @Test func agentAccessSystemTestsReadOnlyDescriptors() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write(
            "Sources/FabricAgentAccess/Catalog/Types.swift",
            "package struct AccessToolDescriptor {}\npackage actor AccessServer {}\npackage struct AccessCatalog {}\n")
        try root.write(
            "Tests/FabricSystemTests/AgentAccess/Generic/ListingTests.swift",
            "import FabricAgentAccess\n\nstruct ListingTests {\n    let descriptors: [AccessToolDescriptor] = []\n    let catalog: AccessCatalog? = nil\n    let server: AccessServer? = nil\n}\n")
        try root.write("Tests/FabricSystemTests/AgentAccess/Generic/Peek.swift", "@testable import FabricAgentAccess\n\nlet descriptor: AccessToolDescriptor? = nil\n")
        try root.write("Tests/FabricSystemTests/AgentAccess/Support/Unrelated.swift", "import FabricJSON\n\nstruct AccessServer {}\n")
        try root.write("Tests/FabricHostTests/HostTests.swift", "import FabricAgentAccess\n\nlet server: AccessServer? = nil\n")

        // Act
        let result = try await root.lint(["--rules", "L34"])

        // Assert
        #expect(result.status == 1)
        #expect(
            Self.lines(result.standardOutput) == [
                "L34 Tests/FabricSystemTests/AgentAccess/Generic/ListingTests.swift:6: AccessServer is FabricAgentAccess's, not a descriptor type; the generic tests read only the catalog's descriptors (agent access 17.5, AA-L4)",
                "L34 Tests/FabricSystemTests/AgentAccess/Generic/Peek.swift:1: the agent-access system tests import FabricAgentAccess without @testable: they read descriptors only (agent access 17.5, AA-L4)",
            ])
    }

    /// L35 (AA-L5): `AccessServer` constructed outside `AgentAccess.compose`, and `AgentAccess.compose` called outside
    /// the agent's composition and the test host's server, are findings; the construction inside `compose`, the two
    /// callers and a test target are not.
    @Test func onlyTheCompositionBuildsTheServer() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write(
            "Sources/FabricAgentAccess/Composition/AgentAccess.swift",
            "enum AgentAccess {\n    static func compose() {\n        _ = AccessServer(catalog: 1)\n    }\n\n    static func other() {\n        _ = AccessServer(catalog: 2)\n    }\n}\n")
        try root.write("Sources/FabricAgentRole/AgentAccessComposition.swift", "func start() { _ = try? AgentAccess.compose(parts) }\n")
        try root.write("Sources/FabricHostKit/AgentAccess/HostAgentAccessServer.swift", "func serve() { _ = try? AgentAccess.compose(parts) }\n")
        try root.write("Sources/FabricAppRole/Rogue.swift", "func rogue() {\n    _ = AccessServer.init(catalog: 3)\n    _ = try? AgentAccess.compose(parts)\n}\n")
        try root.write("Tests/FabricAgentAccessTests/World.swift", "func world() { _ = AccessServer(catalog: 4) }\n")

        // Act
        let result = try await root.lint(["--rules", "L35"])

        // Assert
        #expect(result.status == 1)
        #expect(
            Self.lines(result.standardOutput) == [
                "L35 Sources/FabricAgentAccess/Composition/AgentAccess.swift:7: AccessServer constructed outside AgentAccess.compose; build agent access through AgentAccess.compose(_:) (agent access 2.6, AA-L5)",
                "L35 Sources/FabricAppRole/Rogue.swift:2: AccessServer constructed outside AgentAccess.compose; build agent access through AgentAccess.compose(_:) (agent access 2.6, AA-L5)",
                "L35 Sources/FabricAppRole/Rogue.swift:3: AgentAccess.compose called outside the agent's composition and the test host's server (agent access 2.6, AA-L5)",
            ])
    }

    /// L36 (AA-L6): the app's grant writer or consent submitter named in agent-process code, the anchor's writer named
    /// outside its own file, and an agent-access file other than the step consent submitter on the consent allowlist are
    /// findings; a comment, the anchor writer's own file, an app-side file and another target's allowlist entry are not.
    @Test func agentProcessCodeNeverWritesGrantsOrBuildsConsent() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write(
            "Sources/FabricAgentAccess/Grants/Grants.swift", "// StepConsentSubmitter is the app's\nstruct Grants {\n    let writer: AccessGrantWriter\n}\n")
        try root.write("Sources/FabricPlatform/AgentAccess/KeychainGrantAnchorWriter.swift", "package actor KeychainGrantAnchorWriter: GrantAnchorWriting {}\n")
        try root.write("Sources/FabricAgentRole/Anchor.swift", "let anchor = KeychainGrantAnchorWriter()\n")
        try root.write("Sources/FabricAppRole/Approvals.swift", "let writer: AccessGrantWriter? = nil\n")
        try root.write(
            "scripts/consent-allowlist.txt",
            "Sources/FabricRuntime/AgentAccess/AppSide/StepConsentSubmitter.swift\nSources/FabricAgentAccess/Steps/Consent.swift\nSources/FabricE2EE/Devices.swift\n")

        // Act
        let result = try await root.lint(["--rules", "L36"])

        // Assert
        #expect(result.status == 1)
        #expect(
            Self.lines(result.standardOutput) == [
                "L36 Sources/FabricAgentAccess/Grants/Grants.swift:3: AccessGrantWriter is the app's; agent-process code never writes grants or builds consent (agent access 4.3, 4.7, AA-L6)",
                "L36 Sources/FabricAgentRole/Anchor.swift:1: KeychainGrantAnchorWriter writes the grant anchor; agent-process code reads it only through KeychainGrantAnchor (agent access 4.3, AA-L6)",
                "L36 scripts/consent-allowlist.txt:2: Sources/FabricAgentAccess/Steps/Consent.swift may not build consent: Sources/FabricRuntime/AgentAccess/AppSide/StepConsentSubmitter.swift is the only agent-access file on the consent allowlist (agent access 4.7, AA-L6)",
            ])
    }

    /// L37 (AA-L7): a database reader, a store row type, an SQL string (one-line, or multi-line and raw multi-line
    /// literals whose first content line, after any blank one, starts with a keyword, as the store writes its SQL) and a
    /// constructed `VisibleRoom` in a tool or an event kind are findings; the seam's reads, ordinary text that starts
    /// with "Update", on one line or many, and the framework's own folders are not.
    @Test func toolsAndEventKindsReachTheEngineOnlyThroughTheSeam() async throws {
        // Arrange
        let root = try LintRoot.make()
        try root.write(
            "Sources/FabricAgentAccess/Tools/Reads.swift",
            "enum Reads {\n    let reader: DatabaseReader\n    let row: EventRow\n    let query = \"SELECT * FROM event\"\n    let reads: AccountReads\n    let text = \"Update the room name.\"\n"
                + "    static let multiline = \"\"\"\n        SELECT body FROM event\n        \"\"\"\n"
                + "    static let raw = #\"\"\"\n\n        WITH recent AS (SELECT 1)\n        \"\"\"#\n"
                + "    static let prose = \"\"\"\n        Update the room name.\n        \"\"\"\n}\n")
        try root.write("Sources/FabricAgentAccess/Events/Kinds/Arrived.swift", "enum Arrived {\n    let room = VisibleRoom(id: 1)\n}\n")
        try root.write("Sources/FabricAgentAccess/Composition/Seam.swift", "let reader: DatabaseReader? = nil\n")

        // Act
        let result = try await root.lint(["--rules", "L37"])

        // Assert
        #expect(result.status == 1)
        let seam = "reach the engine through AccountReads, DirectoryReads, DeviceReads or CommandDrafts (agent access 6.0, AA-L7)"
        #expect(
            Self.lines(result.standardOutput) == [
                "L37 Sources/FabricAgentAccess/Events/Kinds/Arrived.swift:2: VisibleRoom is constructed only by the seam; \(seam)",
                "L37 Sources/FabricAgentAccess/Tools/Reads.swift:10: an SQL string reads the store below the seam; \(seam)",
                "L37 Sources/FabricAgentAccess/Tools/Reads.swift:2: DatabaseReader is the store's, below the seam; \(seam)",
                "L37 Sources/FabricAgentAccess/Tools/Reads.swift:3: EventRow is the store's, below the seam; \(seam)",
                "L37 Sources/FabricAgentAccess/Tools/Reads.swift:4: an SQL string reads the store below the seam; \(seam)",
                "L37 Sources/FabricAgentAccess/Tools/Reads.swift:7: an SQL string reads the store below the seam; \(seam)",
            ])
    }
}
