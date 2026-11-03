import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricWork

/// One run of `resetIdentity` stopped at a crash point and resumed on the same store (C67's single-process
/// variant): the crash point asks to fail, which stops the engine the way a lost lease does (nothing records),
/// then a new engine resumes the journal, answering the UIA prompt whenever it parks.
struct CrashRun: Sendable {
    /// The crash point armed.
    let point: String
    /// The step number it was armed at.
    let step: Int
    /// How often the engine stopped at it.
    let crashes: Int
    /// How the operation ended.
    let outcome: IntentOutcome
    /// The journal's account of the end.
    let status: IdentityOperationStatus
    /// The checker's report with the key the end leaves as the default.
    let report: CheckerReport
    /// The other device's reset, in the compensation runs.
    let other: DriverReset?

    /// A reset of an account with an identity, recovery and a backup, stopped once after journal step `k`.
    static func reset(crashingAfterStep k: Int) async throws -> CrashRun {
        try await IdentityScenario.with { scenario in
            let identity = try await scenario.establishIdentity()
            _ = try await scenario.enableBackup(identity)
            let reset = try PreparedIdentityOperation.resetIdentity()
            guard let recoveryKey = reset.recoveryKey else {
                throw IdentitySetupError.noRecoveryKey
            }
            let ended = try await run(reset, in: scenario, armed: "e2ee.afterIdentityStep", at: k)
            let report = try await scenario.checker.check(keys: [try IdentityScenario.base64(of: recoveryKey)])
            return CrashRun(
                point: "e2ee.afterIdentityStep", step: k, crashes: ended.crashes, outcome: ended.outcome,
                status: try await scenario.device.status(ended.id), report: report, other: nil)
        }
    }

    /// A reset that the other device's reset sends into compensation after step 9 was confirmed (the other device
    /// resets just before step 10's own-keys read, so all three compensation steps have work), stopped once
    /// after compensation step `k`.
    static func compensation(crashingAfterStep k: Int) async throws -> CrashRun {
        try await IdentityScenario.with { scenario in
            _ = try await scenario.establishIdentity()
            let other = Recorded<DriverReset>()
            let sender = scenario.device.sender
            sender.after(RequestMatch(.setAccountData, targetContains: "m.secret_storage.default_key")) {
                sender.before(RequestMatch(.queryKeys)) {
                    other.record(try DriverReset(try await scenario.driver.send("full_reset", ["mode": "merge"])))
                }
            }
            let ended = try await run(try PreparedIdentityOperation.resetIdentity(), in: scenario, armed: "e2ee.afterCompensationStep", at: k)
            guard let reset = other.first else {
                throw IdentitySetupError.operationDidNotSucceed("the other device's reset", "never ran")
            }
            let report = try await scenario.checker.check(keys: [reset.key])
            return CrashRun(
                point: "e2ee.afterCompensationStep", step: k, crashes: ended.crashes, outcome: ended.outcome,
                status: try await scenario.device.status(ended.id), report: report, other: reset)
        }
    }

    /// Runs `prepared` with `name(k)` armed to fail, resuming after each stop with the point disarmed, until the
    /// operation settles; then a fresh engine runs once more on the same store, which must find nothing to do. The
    /// point is armed in a crash scope of this run's tasks (the engines it starts inherit it), so an identity
    /// operation of another test that reaches the same point goes on.
    private static func run(_ prepared: PreparedIdentityOperation, in scenario: IdentityScenario, armed name: String, at k: Int) async throws
        -> EndedRun
    {
        let scope = CrashScope(
            world: scenario.device.store.location.paths.directory, rules: [CrashScopeRule(name: name, match: .index(k), action: .fail)])
        return try await CrashPoints.withScope(scope) { () async throws -> EndedRun in
            let started = try await scenario.device.perform(prepared)
            var outcome = started.outcome
            var crashes = 0
            for _ in 0..<Self.roundLimit {
                switch outcome {
                case .parked(.interactiveAuthRequired):
                    outcome = try await scenario.device.answer(started.id, password: scenario.alice.password)
                case .engineStopped:
                    crashes += 1
                    scope.disarm(name: name)
                    outcome = try await scenario.device.drive(started.id)
                case .succeeded, .removed, .failed, .parked, .cancelled:
                    try await scenario.device.settle()
                    return EndedRun(id: started.id, outcome: outcome == .removed ? .succeeded : outcome, crashes: crashes)
                }
            }
            throw IdentitySetupError.operationDidNotSucceed("resumed reset", String(describing: outcome))
        }
    }

    /// The most stops, prompts and resumptions one run may take.
    private static let roundLimit = 8
}

/// An operation run to its end.
private struct EndedRun: Sendable {
    /// The operation.
    let id: IntentID
    /// How it ended.
    let outcome: IntentOutcome
    /// How often the engine stopped at the armed point.
    let crashes: Int
}
