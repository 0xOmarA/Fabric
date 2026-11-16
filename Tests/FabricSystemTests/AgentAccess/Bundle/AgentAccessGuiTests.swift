import AppKit
import FabricCore
import FabricJSON
import FabricRuntime
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Agent access on the real bundle (agent access 3.10, 17.6's bundle row; AA-GUI1): the shipped launchd agent serves
/// the official MCP Python SDK through the bundled `fabric-mcp` while the bundled app launches, takes the account over
/// and quits. The agent's job declares the bundle's Mach service as the bundle's own plist does; the bridge finds it
/// from its enclosing bundle and checks the agent's requirement, and the agent checks the bridge's, so every part of
/// the path is the shipped one.
///
/// The app is launched as the acceptance runner launches a copy (`AppBundleRig.open`: never activated, its window on the
/// built-in display) and the agent's job is a scratch launchd job of the user's session, as the runner's instance jobs
/// are. Not yet run in a check (`.skippedUnderTheScreenRequest`, scripts/expected-skips.txt): on 2026-11-16 the copy,
/// asked to quit through its own quit path (`quitRequested`), answered AppKit "terminate later" and never ended, with
/// the quit sheet's agent and permission reasons silenced; until that is understood it runs only in
/// `scripts/test.sh gui --opt-in` outside the queue. Row F1 checks agent access with the app quit and open. The bundled agent runs on the
/// system clocks, so its ownership is read from `agent.sqlite` with `BundledAgentScenario`'s waits; the app's milestones
/// are its suite report's lines, awaited on the file's writes.
@Suite(.scratchDirectory, .serialized, .enabled(if: GuiSuite.isOptedIn), .skippedUnderTheScreenRequest)
struct AgentAccessGuiTests {
    /// AA-GUI1 `quittingTheAppKeepsAgentAccessServing`: one SDK session through the bundled bridge lists the same tools
    /// before the app launches, while the app owns the account and after the app has quit and the agent owns it again,
    /// on the one connection it opened first and from the one agent process launchd started; and after the quit the
    /// agent's server still answers a call itself, as a refusal of a client nobody approved.
    @Test @MainActor func quittingTheAppKeepsAgentAccessServing() async throws {
        // Arrange
        let report = try AppReport.make(named: "aa-gui1")

        // Act
        let observed = try await BundledAgentScenario.with(agentAccess: .on) { context in
            let agent = try await context.root.waitForPhase(.running, build: context.bundle.build)
            let client = try await MCPClientPeer.start()
            try await client.connect(.bundledBridge(context.bundle.bridge, label: "aa-gui1"), era: .modern)
            let beforeTheApp = try await client.listTools()
            let whileTheAppRuns = try await AppWhileServing.run(context, report: report) {
                try await context.waitUntilYielded()
                return try await client.listTools()
            }
            try await context.waitUntilOwning()
            let afterTheQuit = try await client.listTools()
            let call = ToolCallAnswer(try await client.callTool("list_accounts", arguments: [:]))
            let agentAfter = try await context.root.waitForPhase(.running, build: context.bundle.build)
            try await client.disconnect()
            await client.stop()
            return ServingThroughTheApp(
                agentBefore: agent, agentAfter: agentAfter, beforeTheApp: beforeTheApp, whileTheAppRuns: whileTheAppRuns, afterTheQuit: afterTheQuit,
                call: call)
        }

        // Assert
        #expect(observed.beforeTheApp.contains("list_accounts"))
        #expect(observed.whileTheAppRuns == observed.beforeTheApp)
        #expect(observed.afterTheQuit == observed.beforeTheApp)
        #expect(observed.agentAfter == observed.agentBefore)
        #expect(observed.call.isError)
        #expect(["client_not_approved", "client_unidentifiable"].contains(observed.call.leadingCode))
    }
}

/// The bundled app launched on the agent's root while agent access serves (AA-GUI1).
enum AppWhileServing {
    /// Launches the bundled app of `context` on its root through LaunchServices, waits for its first frame, runs `body`
    /// while it runs, then asks it to quit and returns `body`'s value once it has terminated.
    @MainActor
    static func run<Value: Sendable>(
        _ context: BundledAgentScenario, report: AppReport, _ body: @MainActor () async throws -> Value
    ) async throws -> Value {
        let app = try await AppBundleRig.open(context.bundle, root: context.scenario.root, keychainRun: AgentRoot.keychainRun, report: report.file)
        defer { app.forceTerminate() }
        _ = try await report.line("firstFrame", from: app) { _ in true }
        let value = try await body()
        await AppBundleRig.quitAwaitingExit(app, root: context.scenario.root)
        return value
    }
}

/// What AA-GUI1 observed.
struct ServingThroughTheApp: Sendable {
    /// The agent's pid when the client connected.
    let agentBefore: Int32
    /// The agent's pid after the app quit.
    let agentAfter: Int32
    /// The tools listed before the app launched.
    let beforeTheApp: [String]
    /// The tools listed while the app owned the account.
    let whileTheAppRuns: [String]
    /// The tools listed after the app quit.
    let afterTheQuit: [String]
    /// How the agent answered `list_accounts` after the quit.
    let call: ToolCallAnswer
}
