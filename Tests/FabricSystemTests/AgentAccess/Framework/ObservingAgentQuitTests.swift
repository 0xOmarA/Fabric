import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestStore
import Testing

/// An agent host that only observes an account the app host owns ends when told to quit (agent access 17.3; backbone
/// 3.3; CR-W12-114, reported by W12.7f): alice signs in through the app, an agent host starts beside it serving agent
/// access and bare, its runtime runs an episode over every ownable account and so stands by on `app.lock` for her
/// account, and a `quit` line makes it write `exited` and end while the app goes on owning her account. The standby's
/// `flock` wait used to be a group child that only the app's quit ended, so the host answered the quit and never
/// exited, with agent access and without it. The test awaits the host's own exit, never time: a host that does not
/// end is a hang the runner's watchdog names.
@Suite(.scratchDirectory, .serialized)
struct ObservingAgentQuitTests {
    /// The agent host's episode stands by for alice's account while the app owns it; the host then quits and exits, its
    /// `exited` event not the stop bound's, and the app's lease is the one it held before.
    @Test(arguments: AgentHostServing.allCases)
    func agentHostObservingTheAppsAccountExitsOnQuit(_ serving: AgentHostServing) async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let preferences = try await DevicePreferences.open(FabricPaths(root: rig.root), profile: .host, signals: LocalOnlySignals())
            try await preferences.setAgentAccess(.on)
            let app = try await rig.launch(.app)
            let alice = try await rig.signIn("alice", through: app)
            let generation = try await app.waitForOwning(alice.key)
            try await rig.settle()
            let agent = try await rig.launch(.agent, arguments: serving.arguments)
            try await rig.settle()
            let plan = try await agent.command("probe", ["probe": "servingPlan"]).decode(String.self, at: "plan")

            // Act
            try await agent.quit()
            let exited = try await agent.next(event: "exited") { _ in true }
            try await rig.settle()

            // Assert
            #expect(plan == "own")
            #expect((try? exited.data.decode(Bool.self, at: "bounded")) == nil)
            #expect(!agent.ownership(of: alice.key).map(\.state).contains("owning"))
            #expect(app.ownership(of: alice.key).compactMap(\.generation) == [generation])
        }
    }
}

/// How the agent host of `ObservingAgentQuitTests` is started: serving agent access over the production catalog, or bare.
enum AgentHostServing: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// `--agent-access on` on a port the system picks.
    case agentAccess
    /// No agent access.
    case bare

    /// The host's options.
    var arguments: [String] {
        switch self {
        case .agentAccess: ["--agent-access", "on", "--access-port", "any", "--presenter-authorization", "authorized"]
        case .bare: ["--presenter-authorization", "authorized"]
        }
    }

    /// The case as a test's argument reads.
    var testDescription: String {
        rawValue
    }
}
