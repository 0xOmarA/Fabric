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
    /// The coordinator whose changes are reported.
    let coordinator: OwnershipCoordinator
    /// The health board whose changes are reported.
    let board: HealthBoard
    /// Where events go.
    let output: HostOutput

    /// Reports until the calling task is cancelled.
    func run() async {
        let coordinator = coordinator
        let board = board
        let output = output
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await change in coordinator.stateChanges() {
                    output.event("ownership", Self.describe(account: change.account, state: change.state))
                }
            }
            group.addTask {
                for await snapshot in board.changes() {
                    output.event(
                        "health",
                        JSONObject(members: [
                            JSONObject.Member(key: "account", value: .string(snapshot.account.rawValue)),
                            JSONObject.Member(key: "health", value: .string(String(describing: snapshot.health))),
                        ]))
                }
            }
            await group.waitForAll()
        }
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
