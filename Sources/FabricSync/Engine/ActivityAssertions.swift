/// The App Nap rule of the headless role (PN 1.2.4): the agent holds no activity assertion while idle, and each sync
/// batch and each reconciler pass runs between a begin and an end, so a process at activation policy `.prohibited`
/// with no window is not napped in the middle of one.
///
/// The sync engine and the presentation reconciler take it from their parts; the runtime passes its environment's
/// (`ProcessInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason:)` in the agent, nothing in the
/// app, whose windows keep it awake, and in tests a counter). It lives here because the reconciler's module already
/// depends on this one and neither may depend on the runtime.
///
/// ```swift
/// let held = parts.activity.begin(.syncBatch)
/// let result = await apply(received, plan: plan, elapsed: elapsed, commitAtIssue: commit)
/// held.end()
/// ```
package protocol ActivityAssertions: Sendable {
    /// Begins an assertion for `work`; the caller ends it once the work returned.
    func begin(_ work: AssertedWork) -> any HeldActivity
}

/// One assertion begun by `ActivityAssertions.begin`.
package protocol HeldActivity: Sendable {
    /// Ends the assertion; a second call does nothing.
    func end()
}

/// The work an assertion covers.
package enum AssertedWork: Sendable, Equatable, CaseIterable {
    /// One `/sync` response applied, from the first unit to the last.
    case syncBatch
    /// One pass of the presentation reconciler.
    case reconcilerPass
    /// One agent-access tool call, from its begin step to its answer, never during a wait (agent access 5.9 step 12).
    case agentAccessCall

    /// The reason the operating system shows for the assertion.
    package var reason: String {
        switch self {
        case .syncBatch: "Applying a sync batch"
        case .reconcilerPass: "Updating delivered notifications"
        case .agentAccessCall: "Answering an agent-access call"
        }
    }
}

/// No assertion: the app role, hosts and tests that do not count them.
package struct NoActivityAssertions: ActivityAssertions {
    /// The value.
    package init() {}

    /// An assertion that holds nothing.
    package func begin(_ work: AssertedWork) -> any HeldActivity {
        NothingHeld()
    }
}

/// The assertion `NoActivityAssertions` begins.
private struct NothingHeld: HeldActivity {
    /// Nothing to end.
    func end() {}
}
