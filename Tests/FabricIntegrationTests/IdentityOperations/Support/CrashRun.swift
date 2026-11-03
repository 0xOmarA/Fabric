import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricWork

/// One run of `resetIdentity` killed at a crash point and resumed on the same store (C67's single-process variant;
/// docs/TESTING.md rule 5): the first engine runs inside a crash scope over the device's data root whose `halt` rule
/// kills it at the point, so nothing it does afterwards commits (every later crash point of the scope fails, the
/// store's commit boundaries among them) or reaches the shared doubles, then a new engine outside the scope resumes the
/// journal from the store alone, answering the UIA prompt whenever it parks.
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

    /// Runs `prepared` in a crash scope over the device's root that kills it at `name(k)` (answering the UIA prompt
    /// inside the scope while the kill has not come), then resumes outside it after the kill until the operation
    /// settles; then a fresh engine runs once more on the same store, which must find nothing to do.
    private static func run(_ prepared: PreparedIdentityOperation, in scenario: IdentityScenario, armed name: String, at k: Int) async throws
        -> EndedRun
    {
        let rule = CrashScopeRule(name: name, match: .index(k), action: .halt)
        let world = scenario.device.store.location.paths.directory
        let doomed = try await CrashPoints.withRules([rule], world: world) { scope async throws -> DoomedRun in
            let started = try await scenario.device.perform(prepared)
            var outcome = started.outcome
            while case .parked(.interactiveAuthRequired) = outcome, scope.life == .alive {
                outcome = try await scenario.device.answer(started.id, password: scenario.alice.password)
            }
            return DoomedRun(id: started.id, outcome: outcome, killed: scope.life != .alive)
        }
        var outcome = doomed.outcome
        var crashes = doomed.killed ? 1 : 0
        if doomed.killed {
            outcome = try await scenario.device.drive(doomed.id)
        }
        let started = doomed
        for _ in 0..<Self.roundLimit {
            switch outcome {
            case .parked(.interactiveAuthRequired):
                outcome = try await scenario.device.answer(started.id, password: scenario.alice.password)
            case .engineStopped:
                crashes += 1
                outcome = try await scenario.device.drive(started.id)
            case .succeeded, .removed, .failed, .parked, .cancelled:
                try await scenario.device.settle()
                return EndedRun(id: started.id, outcome: outcome == .removed ? .succeeded : outcome, crashes: crashes)
            }
        }
        throw IdentitySetupError.operationDidNotSucceed("resumed reset", String(describing: outcome))
    }

    /// The most stops, prompts and resumptions one run may take.
    private static let roundLimit = 8
}

/// What the killed first run left.
private struct DoomedRun: Sendable {
    /// The operation.
    let id: IntentID
    /// Its outcome when the scope ended.
    let outcome: IntentOutcome
    /// Whether the scope's `halt` killed the run.
    let killed: Bool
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
