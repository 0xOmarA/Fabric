internal import FabricCore
internal import FabricJSON
internal import FabricNotify

/// The host's reconciler pass observer (PN 4.4 "reconciler passes"): every pass a lease's reconciler ended is written
/// as the event `reconcilerPass`, with its kind (`regular`, or `last` for a yielding owner's), how it ended
/// (`completed`, `stopped` before its record, `presenterFailed`), the requests the presenter accepted and the adds it
/// recorded. A system test that must show a state in which the poster may not act waits for a completed pass that
/// started after that state instead of a fixed time.
///
/// ```
/// ← {"event": "reconcilerPass", "data": {"account": "…", "kind": "regular", "ending": "completed", "adds": 0, "recorded": 0, "at": 812}}
/// ```
struct HostReconcilerPasses: ReconcilerPassObserver {
    /// Where events go.
    let output: HostOutput

    /// Writes the pass as an event.
    func passEnded(_ pass: ReconcilerPassReport, account: AccountKey) async {
        output.event(
            "reconcilerPass",
            JSONObject(members: [
                JSONObject.Member(key: "account", value: .string(account.rawValue)),
                JSONObject.Member(key: "kind", value: .string(Self.name(of: pass.kind))),
                JSONObject.Member(key: "ending", value: .string(Self.name(of: pass.ending))),
                JSONObject.Member(key: "adds", value: .number(JSONNumber(Int64(pass.added)))),
                JSONObject.Member(key: "recorded", value: .number(JSONNumber(Int64(pass.recorded)))),
            ]))
    }

    /// The event's name of a pass kind.
    private static func name(of kind: ReconcilerPassKind) -> String {
        switch kind {
        case .regular: "regular"
        case .last: "last"
        }
    }

    /// The event's name of a pass ending.
    private static func name(of ending: PassEnding) -> String {
        switch ending {
        case .completed: "completed"
        case .stopped: "stopped"
        case .presenterFailed: "presenterFailed"
        }
    }
}
