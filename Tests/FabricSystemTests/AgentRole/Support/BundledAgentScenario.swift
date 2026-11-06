import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestHarness
import Foundation

/// A system scenario whose account is owned by the bundled agent role started by launchd (`AgentBundleRig`): tuwunel
/// behind the proxy, one account signed in through an app-role host that then quits, the root prepared for the agent,
/// and the agent's job loaded.
///
/// Teardown removes the job (the agent receives `SIGTERM`), deletes the login-keychain copies, unregisters the scratch
/// bundle from LaunchServices and lets `SystemScenario` stop the hosts, the peers, the proxy and the server.
///
/// The bundled agent runs on the system clocks (no test-suite setting changes its timing), so the scenario serves the
/// launch and registration tests of the opt-in `gui` suite and its report suite only; its waits are on the real process
/// launchd started and on tuwunel, which no manual clock reaches.
struct BundledAgentScenario: Sendable {
    /// The system scenario.
    let scenario: SystemScenario
    /// The assembled bundle.
    let bundle: GuiAgentBundle
    /// The account the agent owns.
    let account: SystemAccount
    /// The prepared root.
    let root: AgentRoot
    /// The agent's job.
    let job: AgentJob

    /// Runs `body` with the bundled agent owning one account; `environment` goes to the agent's job (the test-suite
    /// settings of `AgentLaunchOptions`, such as `FABRIC_DATA_JOB=footprint`), `keepAlive` sets the job's `KeepAlive`
    /// as the real job has it, and `signing` says how the bundle is signed (`.debuggable` where a tool must read the
    /// agent's memory).
    static func with<Result: Sendable>(
        environment: [String: String] = [:], keepAlive: Bool = false, signing: GuiBundleSigning = .production,
        _ body: @Sendable (BundledAgentScenario) async throws -> Result
    ) async throws -> Result {
        let bundle = try GuiAgentBundle.assemble(signing)
        defer { unregisterFromLaunchServices(bundle.app) }
        return try await SystemScenario.with { scenario in
            let app = try await scenario.launch(.app)
            let account = try await scenario.signIn("agent", through: app)
            _ = try await app.waitForOwning(account.key)
            try await app.quit()
            let root = try await AgentRoot.prepare(scenario.root, for: bundle)
            defer { root.cleanUp() }
            let job = try AgentJob(bundle: bundle, root: scenario.root, keychainRun: AgentRoot.keychainRun, keepAlive: keepAlive, environment: environment)
            try job.start()
            defer { job.stop() }
            let context = BundledAgentScenario(scenario: scenario, bundle: bundle, account: account, root: root, job: job)
            _ = try await root.waitForPhase(.running, build: bundle.build)
            try await context.waitUntilOwning()
            return try await body(context)
        }
    }

    /// Waits until `agent.sqlite` shows the account owned by the agent.
    func waitUntilOwning(timeout: Duration = .seconds(120)) async throws {
        let database = root.root.appending(path: "agent.sqlite").path(percentEncoded: false)
        try await eventually("the bundled agent owns the account", timeout: timeout, interval: .milliseconds(250)) {
            let outcome = try ToolRun.run("/usr/bin/sqlite3", ["-readonly", database, "SELECT ownership FROM agent_account"])
            return outcome.standardOutput.split(separator: "\n").contains { $0 == "\(OwnershipCode.owning.rawValue)" }
        }
    }

    /// Waits until the agent has nothing left to fetch: its newest `/sync` through the proxy has been waiting for 3 s
    /// (tuwunel answers a long poll at once while events are pending, so a waiting one means the catch-up is applied).
    func waitUntilCaughtUp(timeout: Duration = .seconds(600)) async throws {
        try await eventually("the bundled agent's catch-up is applied", timeout: timeout, interval: .seconds(1)) {
            let syncs = try await scenario.proxy.log().filter { $0.path.hasSuffix("/sync") }
            guard let newest = syncs.last, newest.progress == .inFlight else {
                return false
            }
            try await Task.sleep(for: .seconds(3))
            let later = try await scenario.proxy.log(since: newest.index).filter { $0.path.hasSuffix("/sync") }
            return later.first?.index == newest.index && later.first?.progress == .inFlight
        }
    }

    /// The account's store file, as `sqlite3` opens it.
    var store: String {
        StoreLocation(root: FabricPaths(root: root.root), account: account.key).paths.store.path(percentEncoded: false)
    }

    /// Waits until the fixture data job's row is gone from the account store (`DataJobProbe`): the agent ran the job to
    /// its end.
    func waitUntilDataJobFinished(timeout: Duration = .seconds(600)) async throws {
        let store = store
        try await eventually("the fixture data job ran to its end", timeout: timeout, interval: .milliseconds(500)) {
            try !DataJobProbe.isRunning(store)
        }
    }

    /// Removes the scratch bundle from the LaunchServices database, so LaunchServices never launches a stale copy.
    private static func unregisterFromLaunchServices(_ app: URL) {
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        _ = try? ToolRun.run(lsregister, ["-u", app.path(percentEncoded: false)])
    }
}
