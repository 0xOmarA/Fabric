import FabricAppRole
import FabricTestHarness
import Foundation

/// One capability test's world (PLAN W15.2): the capability server (a tenant of the shared tuwunel, its listener and
/// time line, the nio counterparts) and every app the test launched on it. `run` ends them all whatever the body did:
/// it quits each app, then closes the server, and rethrows the body's error first.
///
/// ```swift
/// @Test func sendFromTheComposerReachesNioAndTuwunel() async throws {
///     try await CapabilityScenario.run { scenario in
///         let bob = try await scenario.server.counterpart(prefix: "bob")
///         let app = try await scenario.launchApp()
///     }
/// }
/// ```
@MainActor
final class CapabilityScenario {
    /// The server side.
    let server: CapabilityServer
    /// The apps launched, quit when the scenario ends.
    private var apps: [CapabilityApp] = []
    /// The agents launched, stopped when the scenario ends, before the apps quit.
    private var agents: [CapabilityAgent] = []
    /// The MCP clients started, stopped when the scenario ends.
    private var clients: [CapabilityMCPClient] = []

    /// A scenario over `server`.
    private init(server: CapabilityServer) {
        self.server = server
    }

    /// Runs `body` in a new scenario for the test `test` of `file` (the calling test's own by default, which names the
    /// tenant), then ends it.
    static func run(test: String = #function, file: String = #fileID, _ body: (CapabilityScenario) async throws -> Void) async throws {
        let scenario = CapabilityScenario(server: try await CapabilityServer.open(test: test, file: file))
        let outcome: Result<Void, any Error>
        do {
            try await body(scenario)
            outcome = .success(())
        } catch {
            outcome = .failure(error)
        }
        for client in scenario.clients {
            await client.stop()
        }
        var stopped: Result<Void, any Error> = .success(())
        for agent in scenario.agents {
            do {
                try await agent.stop()
            } catch {
                stopped = .failure(error)
            }
        }
        for app in scenario.apps {
            await app.quit()
        }
        let closed: Result<Void, CapabilityServerFailure>
        do throws(CapabilityServerFailure) {
            try await scenario.server.close()
            closed = .success(())
        } catch {
            closed = .failure(error)
        }
        try outcome.get()
        try stopped.get()
        try closed.get()
    }

    /// Launches the app as it ships on the scenario's server (`CapabilityApp.launch(on:calls:)`), its calls over `calls`'
    /// media.
    func launchApp(calls: any CallMediaMaking = RefusingCallMedia()) async throws -> CapabilityApp {
        let app = try await CapabilityApp.launch(on: server, calls: calls)
        apps.append(app)
        return app
    }

    /// Launches the app as it ships on a Mac of its own whose launchd starts the agent as it ships when the app
    /// registers it (`CapabilityMac(withAgent:)`, `CapabilityAgent`), and settles until the agent runs and its
    /// composition has started agent access's listener, which production does once agent access is composed (a
    /// composition that never starts it fails here at rest, not at a client's first call): the app and the agent share
    /// the Mac's clock, data root, Keychain, signals and notification centre, and the agent's requests go through the
    /// same listener as the app's.
    func launchAppWithAgent() async throws -> (app: CapabilityApp, agent: CapabilityAgent) {
        let mac = try CapabilityMac(withAgent: true)
        let agent = try await CapabilityAgent.prepare(on: mac)
        agents.append(agent)
        let app = try await CapabilityApp.launch(on: server, mac: mac)
        apps.append(app)
        try await app.settle("the agent started by the app's registration, agent access listening") { agent.isRunning && agent.accessStarted }
        return (app, agent)
    }

    /// Starts an MCP client, the official Python SDK, that connects through the shipped relay to `agent`'s agent access
    /// as the client app `identity` (`CapabilityMCPClient`).
    func connectClient(to agent: CapabilityAgent, as identity: String) async throws -> CapabilityMCPClient {
        let client = try await CapabilityMCPClient.connect(to: agent, as: identity)
        clients.append(client)
        return client
    }
}
