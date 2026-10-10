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
    /// The coordinator's ownership changes, subscribed when the reporter was made.
    private let ownership: AsyncStream<OwnershipChange>
    /// The health board whose health is reported.
    private let board: HealthBoard
    /// Where events go.
    private let output: HostOutput

    /// A reporter of `coordinator`'s and `board`'s changes. The ownership subscription is taken here, before the host
    /// starts the runtime, because a subscription receives only what is published after it, and the coordinator
    /// publishes each state once.
    init(coordinator: OwnershipCoordinator, board: HealthBoard, output: HostOutput) {
        ownership = coordinator.stateChanges()
        self.board = board
        self.output = output
    }

    /// Reports until the calling task is cancelled. Health starts with what the board shows when this task starts
    /// (`HealthBoard.follow()`): the runtime runs beside this task and may report first (an app shows a retired
    /// account's `storeIntegrity` as soon as it reads the account set, C13), and a change the board published
    /// before a subscription existed is never published again.
    func run() async {
        let ownership = ownership
        let following = await board.follow()
        let output = output
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await change in ownership {
                    output.event("ownership", Self.describe(account: change.account, state: change.state))
                }
            }
            group.addTask {
                for snapshot in following.current {
                    Self.reportHealth(snapshot, to: output)
                }
                for await snapshot in following.changes {
                    Self.reportHealth(snapshot, to: output)
                }
            }
            await group.waitForAll()
        }
    }

    /// Writes one account's health as a `health` event.
    private static func reportHealth(_ snapshot: HealthSnapshot, to output: HostOutput) {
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
