internal import FabricJSON
internal import FabricSync
internal import Synchronization

/// The host's activity assertions (PN 1.2.4; PN 4.4 "presenter calls with role and timestamp"): every sync batch and
/// every reconciler pass of the host's owners begins and ends an assertion, and the host reports each as the event
/// `activity`, so a test can wait until a pass it caused has run to its end instead of a fixed time. The end of a pass
/// does not show that no other pass is to come (a trigger that landed while it ran schedules one): a test that needs
/// every pass over before it changes what a pass would do, as PN-S4's last-pass point does before the permission comes
/// back, asks the `reconciler` line instead (`ReconcilerSettlement`). The host is a command-line process that App Nap
/// does not throttle, so it holds no process activity itself.
///
/// ```
/// ← {"event": "activity", "data": {"work": "reconcilerPass", "state": "begun", "at": 812}}
/// ← {"event": "activity", "data": {"work": "reconcilerPass", "state": "ended", "at": 840}}
/// ```
struct HostActivity: ActivityAssertions {
    /// Where events go.
    let output: HostOutput

    /// Reports the beginning of `work` and returns the assertion that reports its end.
    func begin(_ work: AssertedWork) -> any HeldActivity {
        output.event("activity", Self.data(work, state: "begun"))
        return ReportedActivity(output: output, work: work)
    }

    /// The event data of `work` in `state`.
    static func data(_ work: AssertedWork, state: String) -> JSONObject {
        JSONObject(members: [
            JSONObject.Member(key: "work", value: .string(name(of: work))), JSONObject.Member(key: "state", value: .string(state)),
        ])
    }

    /// The wire name of `work`.
    static func name(of work: AssertedWork) -> String {
        switch work {
        case .syncBatch: "syncBatch"
        case .reconcilerPass: "reconcilerPass"
        case .agentAccessCall: "agentAccessCall"
        }
    }
}

/// One reported assertion, whose end is reported once.
private final class ReportedActivity: HeldActivity {
    /// Where events go.
    private let output: HostOutput
    /// The work it covers.
    private let work: AssertedWork
    /// Whether the end was reported.
    private let ended = Mutex(false)

    /// An assertion over `work` reporting to `output`.
    init(output: HostOutput, work: AssertedWork) {
        self.output = output
        self.work = work
    }

    /// Reports the end; a second call does nothing.
    func end() {
        let first = ended.withLock { ended in
            defer { ended = true }
            return !ended
        }
        if first {
            output.event("activity", HostActivity.data(work, state: "ended"))
        }
    }
}
