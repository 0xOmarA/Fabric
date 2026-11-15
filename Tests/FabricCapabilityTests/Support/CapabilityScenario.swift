import FabricAppRole
import FabricNet
import FabricRuntime
import FabricTestHarness
import FabricUI
import Foundation

/// One capability test's world (PLAN W15.2): the capability server (a tenant of the shared tuwunel, its time line, the
/// nio counterparts) and every app the test launched on it, each with a listener of its own, so a test may launch
/// several (two devices of one user, two people). `run` ends them all whatever the body did: it quits each app, then
/// closes the server, and rethrows the body's error first, then the first teardown failure.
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
    /// tenant) on a tenant of the shared `homeserver` server configured as `configuration`, then ends it. A test that
    /// holds on Synapse as well takes the server as its argument (`@Test(arguments: HomeserverKind.allCases)`) and
    /// passes it here.
    static func run(
        test: String = #function, file: String = #fileID, configuration: ServerConfiguration = .standard, on homeserver: HomeserverKind = .tuwunel,
        _ body: (CapabilityScenario) async throws -> Void
    ) async throws {
        try await run(server: try await CapabilityServer.open(test: test, file: file, configuration: configuration, homeserver: homeserver), body)
    }

    /// Runs `body` in a new scenario on `server`, a capability server the test opened itself (one over a Synapse of its
    /// own, `CapabilityServer.open(test:file:on:)`), then ends it as `run(test:file:configuration:on:_:)` does.
    static func run(server: CapabilityServer, _ body: (CapabilityScenario) async throws -> Void) async throws {
        let scenario = CapabilityScenario(server: server)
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
        var quit: Result<Void, any Error> = .success(())
        for app in scenario.apps {
            do {
                try await app.quit()
            } catch {
                if case .success = quit {
                    quit = .failure(error)
                }
            }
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
        try quit.get()
        try closed.get()
    }

    /// Launches the app as it ships on the scenario's server (`CapabilityApp.launch(on:mac:calls:display:location:wire:)`),
    /// on `mac` (a Mac of its own by default), its calls over `calls`' media, drawing with the accessibility display
    /// settings `display`, reading positions from `location` (a stand-in: a test never asks macOS for one); `wire` wraps
    /// the app's production transport (`CapabilityApp.launch`).
    func launchApp(
        on mac: CapabilityMac? = nil, calls: any CallMediaMaking = RefusingCallMedia(), display: DisplayOptions = .standard,
        location: any LocationSource = FixedLocationSource(.refused(.restricted)),
        wire: @escaping (any HTTPTransport, FaultProxy) -> any HTTPTransport = { transport, _ in transport }, sessionEvents: SessionEventSource = .none
    ) async throws -> CapabilityApp {
        let app = try await CapabilityApp.launch(
            on: server, mac: mac, calls: calls, display: display, location: location, wire: wire, sessionEvents: sessionEvents)
        apps.append(app)
        return app
    }

    /// Launches the app again on the Mac of `quit`, an app of this scenario that quit, through its listener: the account it
    /// signed in to comes back from that Mac's data root and Keychain and keeps its homeserver.
    func relaunch(after quit: CapabilityApp) async throws -> CapabilityApp {
        let app = try await CapabilityApp.launch(on: server, mac: quit.mac, reusing: quit.listener)
        apps.append(app)
        return app
    }

    /// Launches the app again after `quit` quit, while its agent ran alone (`CapabilityApp.relaunch(after:leaving:calls:)`);
    /// its calls use `calls`' media.
    func relaunchApp(after quit: CapabilityApp, leaving alone: AgentAlone, calls: any CallMediaMaking) async throws -> CapabilityApp {
        let app = try await CapabilityApp.relaunch(after: quit, leaving: alone, calls: calls)
        apps.append(app)
        return app
    }

    /// Launches the app as it ships on `mac` (a Mac of its own by default) whose system browser sheet is `sheet`, which the
    /// test ends as the person in it would (`TestSheet`).
    func launchApp(on mac: CapabilityMac? = nil, sheet: TestSheet) async throws -> CapabilityApp {
        let app = try await CapabilityApp.launch(on: server, mac: mac, browser: sheet)
        apps.append(app)
        return app
    }

    /// Launches the app as it ships on a Mac of its own whose launchd starts the agent as it ships when the app
    /// registers it (`CapabilityMac(withAgent:)`, `CapabilityAgent`), and settles until the agent runs and its
    /// composition has started agent access's listener, which production does once agent access is composed (a
    /// composition that never starts it fails here at rest, not at a client's first call): the app and the agent share
    /// the Mac's clock, data root, Keychain, signals and notification centre, and the agent's requests go through the
    /// app's listener, the homeserver the account was signed in to.
    /// The app's calls use `calls`' media.
    func launchAppWithAgent(calls: any CallMediaMaking = RefusingCallMedia()) async throws -> (app: CapabilityApp, agent: CapabilityAgent) {
        let mac = try CapabilityMac(withAgent: true)
        let agent = try await CapabilityAgent.prepare(on: mac)
        agents.append(agent)
        let app = try await CapabilityApp.launch(on: server, mac: mac, calls: calls)
        apps.append(app)
        try await app.settle("the agent started by the app's registration, agent access listening") { agent.isRunning && agent.accessStarted }
        return (app, agent)
    }

    /// Starts an MCP client, the official Python SDK, that connects through the shipped relay to `agent`'s agent access
    /// as the client app `identity` (`CapabilityMCPClient`).
    func connectClient(to agent: CapabilityAgent, as identity: String, channel: Bool = false) async throws -> CapabilityMCPClient {
        let client = try await CapabilityMCPClient.connect(to: agent, as: identity, channel: channel)
        clients.append(client)
        return client
    }
}
