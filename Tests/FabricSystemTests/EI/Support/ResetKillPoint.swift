import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation
import Testing

/// A point of `resetIdentity` where C67's system test kills the app host (EI 1.28, 4.3): after journal step k, or after
/// compensation step k of a reset that another device's reset sends into compensation.
enum ResetKillPoint: Sendable, CustomTestStringConvertible {
    /// `e2ee.afterIdentityStep(k)` of an account with recovery and a backup (step 12 carries the backup forward).
    case identityStep(Int)
    /// `e2ee.afterCompensationStep(k)` of an account with recovery and no backup: another device resets while the
    /// answer of our step 9 is held at the proxy (its request already landed), so step 10 finds the other master
    /// published and every compensation step has work.
    case compensationStep(Int)

    /// Every point: the thirteen journal steps and the three compensation steps.
    static let all: [ResetKillPoint] = (1...13).map { .identityStep($0) } + (1...3).map { .compensationStep($0) }

    /// The point as written in rules.
    var testDescription: String {
        switch self {
        case .identityStep(let k): "afterIdentityStep(\(k))"
        case .compensationStep(let k): "afterCompensationStep(\(k))"
        }
    }

    /// The rule that kills the host there.
    var rule: CrashPointRule {
        switch self {
        case .identityStep(let k): CrashPointRule(name: "e2ee.afterIdentityStep", index: .exactly(k), action: .terminate)
        case .compensationStep(let k): CrashPointRule(name: "e2ee.afterCompensationStep", index: .exactly(k), action: .terminate)
        }
    }

    /// Whether a run reaches the point: step 13's commit ends the journal, so no request follows it.
    var isReachable: Bool {
        switch self {
        case .identityStep(let k): k < 13
        case .compensationStep: true
        }
    }

    /// The outcome the resumed host's `status` reports.
    var expectedOutcome: String {
        switch self {
        case .identityStep: "succeeded"
        case .compensationStep: "concurrentReset"
        }
    }

    /// Whether the account has a backup, which the checker then reports.
    var hasBackup: Bool {
        switch self {
        case .identityStep: true
        case .compensationStep: false
        }
    }

    /// The key IDs every secret must be filed under at the end, given the default key then and the default key before
    /// the reset: only the default after our reset (step 11 removed the superseded copies, step 12 moved the backup
    /// key); after compensation, the other device's default and the old key its merge kept, and never ours.
    func expectedKeyIds(defaultKey: String?, oldKey: String) -> [String: Set<String>] {
        let crossSigning = ["m.cross_signing.master", "m.cross_signing.self_signing", "m.cross_signing.user_signing"]
        switch self {
        case .identityStep:
            let names = crossSigning + ["m.megolm_backup.v1"]
            return Dictionary(uniqueKeysWithValues: names.map { ($0, Set([defaultKey].compactMap { $0 })) })
        case .compensationStep:
            return Dictionary(uniqueKeysWithValues: crossSigning.map { ($0, Set([defaultKey, oldKey].compactMap { $0 })) })
        }
    }

    /// Sets up recovery over the identity the owner bootstraps (and, for the journal steps, the backup) for `account`
    /// through `app`.
    func prepare(_ account: SystemAccount, through app: SystemHost, in scenario: SystemScenario) async throws {
        try await app.setUpRecovery(account, in: scenario)
        if hasBackup {
            try await app.succeededIdentity("enableBackup", account: account)
        }
    }

    /// Starts the reset in `doomed` (armed with `rule`), lets another device reset meanwhile for the compensation
    /// points, waits for the kill, resumes in a fresh app host and judges the end with the surviving key. A point the
    /// run cannot reach ends with the reset's answer: the doomed host is then quit, so its clean exit (not a deadline)
    /// says it never died there.
    func run(_ doomed: SystemHost, account: SystemAccount, in scenario: SystemScenario) async throws -> ResetKillRun {
        let oldKey = try await scenario.defaultSecretStorageKey(of: account.user)
        switch self {
        case .identityStep:
            let answer = try? await doomed.identity("resetIdentity", account: account)
            if !isReachable {
                // The answer means the journal ended without reaching the point, and no later request can reach it:
                // quitting the doomed host is the clean exit `waitForCrashPoint` answers `false` for.
                try await doomed.quit()
            }
            return try await Self.resume(after: doomed, answer: answer, survivor: nil, oldKey: oldKey, account: account, in: scenario)
        case .compensationStep:
            let other = try await SecondSession.login(account.user, in: scenario)
            let held = try await scenario.proxy.addRule(
                ProxyMatch(method: .put, path: "^/_matrix/client/v3/user/[^/]+/account_data/m\\.secret_storage\\.default_key$"),
                .hold(name: "c67-step9", until: .release), times: 1)
            async let started = doomed.identity("resetIdentity", account: account)
            try await eventually("our step 9 landed and its answer is held", timeout: .seconds(120), interval: .milliseconds(200)) {
                !(try await scenario.proxy.pending().holds.isEmpty)
            }
            let reset = try await IdentityDriver.with(other.account, in: scenario) { driver in try await driver.fullReset() }
            try await scenario.proxy.removeRule(held)
            _ = try await scenario.proxy.release(name: "c67-step9")
            let answer = try? await started
            return try await Self.resume(after: doomed, answer: answer, survivor: reset, oldKey: oldKey, account: account, in: scenario)
        }
    }

    /// Waits for `doomed` to die, resumes the journal in a fresh app host and checks the end with the key that should
    /// be the default: ours (from the answer, or the resumed status) or `survivor`'s.
    private static func resume(
        after doomed: SystemHost, answer: JSONView?, survivor: DriverReset?, oldKey: String, account: SystemAccount, in scenario: SystemScenario
    ) async throws -> ResetKillRun {
        let killed = try await doomed.waitForCrashPoint()
        let resumed = try await scenario.launch(.app)
        try await resumed.waitForOwning(account.key)
        let status = try await resumed.identity("status", account: account)
        let key = try survivor?.key ?? (answer ?? status).decode(String.self, at: "key")
        let verdict = try await IdentityChecker.with(account.user, in: scenario) { checker in try await checker.check(keys: [key]) }
        return ResetKillRun(killed: killed, outcome: try status.decode(String.self, at: "outcome"), verdict: verdict, oldKey: oldKey)
    }
}

/// What one killed and resumed reset left.
struct ResetKillRun: Sendable {
    /// The host died at the armed point.
    let killed: Bool
    /// The operation's outcome as the resumed host reports it.
    let outcome: String
    /// The checker's verdict with the key that should be the default.
    let verdict: IdentityVerdict
    /// The default key ID before the reset.
    let oldKey: String
}
