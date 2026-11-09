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
        try closed.get()
    }

    /// Launches the app as it ships on the scenario's server (`CapabilityApp.launch(on:calls:)`), its calls over `calls`'
    /// media.
    func launchApp(calls: any CallMediaMaking = RefusingCallMedia()) async throws -> CapabilityApp {
        let app = try await CapabilityApp.launch(on: server, calls: calls)
        apps.append(app)
        return app
    }
}
