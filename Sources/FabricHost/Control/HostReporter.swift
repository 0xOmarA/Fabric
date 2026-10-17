internal import FabricCore
internal import FabricJSON
internal import FabricRuntime
internal import FabricStore

/// Writes the runtime's observable transitions as events (PN 4.4 "Events on stdout"): every ownership state change of
/// every account (with the generation of an owning lease and the reason of an observing or yielding one) and every
/// delivery-health change.
///
/// ```
/// ← {"event": "ownership", "data": {"account": "…", "state": "owning", "generation": 4, "at": 812}}
/// ← {"event": "health", "data": {"account": "…", "health": "degraded(syncStalled)", "at": 9120}}
/// ```
struct HostReporter: Sendable {
    /// The coordinator's and the board's changes, followed from before the host starts the runtime.
    private let reports: AccountReports
    /// Where events go.
    private let output: HostOutput

    /// A reporter of `coordinator`'s and `board`'s changes. Both are followed here (`AccountReports.open`), before the
    /// host starts the runtime, because each ownership state and each health change is published once: the runtime
    /// may report first (an app shows a retired account's `storeIntegrity` as soon as it reads the account set, C13),
    /// and a problem the board shows when the reporter opens is reported as well.
    static func open(coordinator: OwnershipCoordinator, board: HealthBoard, output: HostOutput) async -> HostReporter {
        HostReporter(reports: await AccountReports.open(coordinator: coordinator, board: board), output: output)
    }

    /// A reporter of opened reports.
    private init(reports: AccountReports, output: HostOutput) {
        self.reports = reports
        self.output = output
    }

    /// Reports until the calling task is cancelled.
    func run() async {
        await reports.run(into: HostEventSink(output: output))
    }

    /// Writes one account's health as a `health` event.
    fileprivate static func reportHealth(_ snapshot: HealthSnapshot, to output: HostOutput) {
        output.event(
            "health",
            JSONObject(members: [
                JSONObject.Member(key: "account", value: .string(snapshot.account.rawValue)),
                JSONObject.Member(key: "health", value: .string(String(describing: snapshot.health))),
            ]))
    }

    /// The event data of one account's ownership state.
    static func describe(account: AccountKey, state: OwnershipState) -> JSONObject {
        var data = JSONObject(members: [JSONObject.Member(key: "account", value: .string(account.rawValue))])
        data["state"] = .string(stateName(state))
        switch state {
        case .owning(let generation):
            data["generation"] = .number(JSONNumber(generation.value))
        case .observing(let reason):
            data["reason"] = .string(String(describing: reason))
        case .yielding(let reason):
            data["reason"] = .string(String(describing: reason))
        case .acquiring:
            break
        }
        return data
    }

    /// The name of a state.
    static func stateName(_ state: OwnershipState) -> String {
        switch state {
        case .observing: "observing"
        case .acquiring: "acquiring"
        case .owning: "owning"
        case .yielding: "yielding"
        }
    }
}

/// The host's events of what `AccountReports` follows.
private struct HostEventSink: AccountReportSink {
    /// Where events go.
    let output: HostOutput

    /// An `ownership` event.
    func ownershipChanged(_ change: OwnershipChange) async {
        output.event("ownership", HostReporter.describe(account: change.account, state: change.state))
    }

    /// A `health` event.
    func healthChanged(_ snapshot: HealthSnapshot) async {
        HostReporter.reportHealth(snapshot, to: output)
    }
}
