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
/// Teardown removes the job (the agent receives `SIGTERM`), unregisters the scratch bundle from LaunchServices and lets
/// `SystemScenario` stop the hosts, the peers, the proxy and the server. Nothing reaches the login keychain: the agent
/// reads the account's sealing item from the root's keychain file (`AgentRoot`).
///
/// The bundled agent runs on the system clocks (no test-suite setting changes its timing): it is the shipped executable,
/// which no manual clock reaches. So the bundle checks that gate (`BundledAgentTests` in the system step,
/// `AgentAccessGuiTests` in the gui step) and the report suites wait on the real process launchd started and on tuwunel.
/// The agent's state reaches the test only through files no event announces (`agent.sqlite`, the account store), so those
/// waits poll them with this file's own helper (`agentPoll`), each bounded by its timeout, and no other test can call it.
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
    /// agent's memory). With `agentAccess` the Settings preference is written as it says and the job declares the
    /// bundle's agent-access Mach service (`<bundle id>.mcp`) as the bundle's own plist does, so the bundled bridge
    /// reaches the agent (agent access 3.2, 3.4); without it the job declares none, as the agent jobs of these suites
    /// did before agent access.
    static func with<Result: Sendable>(
        environment: [String: String] = [:], keepAlive: Bool = false, signing: GuiBundleSigning = .production, agentAccess: AgentAccessPreference? = nil,
        _ body: @Sendable (BundledAgentScenario) async throws -> Result
    ) async throws -> Result {
        let bundle = try GuiAgentBundle.assemble(signing)
        defer { unregisterFromLaunchServices(bundle.app) }
        return try await SystemScenario.with { scenario in
            let app = try await scenario.launch(.app)
            let account = try await scenario.signIn("agent", through: app)
            _ = try await app.waitForOwning(account.key)
            // The agent takes over only a store whose first sync was applied (an uninitialised store waits for the app,
            // PN 1.3.2), so the host quits once it holds a sync token, never merely once it owns the account.
            _ = try await app.readAfterEachPass { () async throws -> String? in try await app.syncToken(of: account.key) }
            try await app.quit()
            let root = try await AgentRoot.prepare(scenario.root, for: bundle)
            defer { root.cleanUp() }
            var services: [String] = []
            if let agentAccess {
                let preferences = try await DevicePreferences.open(FabricPaths(root: scenario.root), profile: .host, signals: LocalOnlySignals())
                try await preferences.setAgentAccess(agentAccess)
                services = [try bundle.identifier + ".mcp"]
            }
            let job = try AgentJob(
                bundle: bundle, root: scenario.root, keychainRun: AgentRoot.keychainRun, keepAlive: keepAlive, environment: environment,
                machServices: services)
            try job.start()
            defer { job.stop() }
            let context = BundledAgentScenario(scenario: scenario, bundle: bundle, account: account, root: root, job: job)
            _ = try await root.waitForPhase(.running, build: bundle.build)
            try await context.waitUntilOwning()
            return try await body(context)
        }
    }

    /// Removes the agent's job and waits until the agent it ran has exited: `launchctl bootout` returns once launchd has
    /// sent `SIGTERM`, while the agent may still hold the account store open, so a write beside it would meet a lock.
    func stopAgentAwaitingExit(timeout: Duration = .seconds(60)) async throws {
        let running = try job.pid()
        job.stop()
        guard let running else {
            return
        }
        try await agentPoll("the stopped agent (pid \(running)) exits", timeout: timeout, interval: .milliseconds(100)) {
            kill(running, 0) != 0
        }
    }

    /// Waits until `agent.sqlite` shows the account owned by the agent.
    func waitUntilOwning(timeout: Duration = .seconds(120)) async throws {
        let database = root.root.appending(path: "agent.sqlite").path(percentEncoded: false)
        try await agentPoll("the bundled agent owns the account", timeout: timeout, interval: .milliseconds(250)) {
            let outcome = try ToolRun.run("/usr/bin/sqlite3", ["-readonly", database, "SELECT ownership FROM agent_account"])
            return outcome.standardOutput.split(separator: "\n").contains { $0 == "\(OwnershipCode.owning.rawValue)" }
        }
    }

    /// Waits until `agent.sqlite` shows the account no longer owned by the agent: it yielded it to the app.
    func waitUntilYielded(timeout: Duration = .seconds(120)) async throws {
        let database = root.root.appending(path: "agent.sqlite").path(percentEncoded: false)
        try await agentPoll("the bundled agent yields the account", timeout: timeout, interval: .milliseconds(250)) {
            let outcome = try ToolRun.run("/usr/bin/sqlite3", ["-readonly", database, "SELECT ownership FROM agent_account"])
            return !outcome.standardOutput.split(separator: "\n").contains { $0 == "\(OwnershipCode.owning.rawValue)" }
        }
    }

    /// Waits until the agent has nothing left to fetch: its newest `/sync` through the proxy has been waiting for 3 s
    /// (tuwunel answers a long poll at once while events are pending, so a waiting one means the catch-up is applied).
    func waitUntilCaughtUp(timeout: Duration = .seconds(600)) async throws {
        try await agentPoll("the bundled agent's catch-up is applied", timeout: timeout, interval: .seconds(1)) {
            let syncs = try await scenario.proxy.log().filter { $0.path.hasSuffix("/sync") }
            guard let newest = syncs.last, newest.progress == .inFlight else {
                return false
            }
            try await Task.sleep(for: .seconds(3))
            let later = try await scenario.proxy.log(since: newest.index).filter { $0.path.hasSuffix("/sync") }
            return later.first?.index == newest.index && later.first?.progress == .inFlight
        }
    }

    /// How many `m.room.encrypted` events the account's store holds, read with `sqlite3` beside the agent.
    func encryptedEventCount() throws -> Int {
        let outcome = try ToolRun.require("/usr/bin/sqlite3", ["-readonly", storePath, "SELECT count(*) FROM event WHERE type = 'm.room.encrypted'"])
        guard let count = Int(outcome.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw AgentRigError.tool("the account store has no event count: \(outcome.standardOutput)")
        }
        return count
    }

    /// Waits until the account's store holds `count` `m.room.encrypted` events: the agent placed every message sent so
    /// far.
    func waitUntilStored(encryptedEvents count: Int, timeout: Duration = .seconds(120)) async throws {
        try await agentPoll("the bundled agent stores \(count) encrypted events", timeout: timeout, interval: .milliseconds(100)) {
            try encryptedEventCount() >= count
        }
    }

    /// Waits until the suite fixture job's `migration_job` row is gone: the chunk that finishes the job deletes it.
    func waitUntilDataJobEnds(timeout: Duration = .seconds(600)) async throws {
        try await agentPoll("the bundled agent finishes the fixture job", timeout: timeout, interval: .milliseconds(500)) {
            try !DataJobProbe.isRunning(storePath)
        }
    }

    /// The account store's path.
    var storePath: String {
        StoreLocation(root: FabricPaths(root: root.root), account: account.key).paths.store.path(percentEncoded: false)
    }

    /// Removes the scratch bundle from the LaunchServices database, so LaunchServices never launches a stale copy.
    private static func unregisterFromLaunchServices(_ app: URL) {
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        _ = try? ToolRun.run(lsregister, ["-u", app.path(percentEncoded: false)])
    }
}

extension AgentRoot {
    /// Waits until the agent reports `phase` with `build` in `agent.sqlite`; returns its pid.
    func waitForPhase(_ phase: AgentPhaseCode, build: BuildStamp, timeout: Duration = .seconds(60)) async throws -> Int32 {
        try await agentPollValue("the agent reports phase \(phase)", timeout: timeout, interval: .milliseconds(200)) { () async throws -> Int32? in
            guard case .reported(let row) = try await status(), row.phase == .known(phase), row.build == build else {
                return nil
            }
            return row.pid
        }
    }
}

/// Polls `condition` until it holds, failing with `HarnessFailure.timedOut` naming `what` once `timeout` has passed on
/// the continuous clock; `agentPollValue` for a condition.
private func agentPoll(_ what: String, timeout: Duration, interval: Duration, _ condition: () async throws -> Bool) async throws {
    let _: Void = try await agentPollValue(what, timeout: timeout, interval: interval) { () async throws -> Void? in
        try await condition() ? () : nil
    }
}

/// Reads `produce` until it returns a value and returns it, pausing `interval` on the continuous clock between reads and
/// failing with `HarnessFailure.timedOut` naming `what` once `timeout` has passed: the wait on the bundled agent's
/// files, which only this opt-in support reads.
private func agentPollValue<Value>(_ what: String, timeout: Duration, interval: Duration, _ produce: () async throws -> Value?) async throws -> Value {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while true {
        if let value = try await produce() {
            return value
        }
        guard clock.now < deadline else {
            throw HarnessFailure.timedOut(what: what)
        }
        try await clock.sleep(for: interval)
    }
}
