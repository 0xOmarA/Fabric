import FabricCore
import FabricStore
import FabricSync
import FabricTestHarness

/// Runs the sync engine until the store's commits reach a state, without polling (docs/TESTING.md rule 2).
///
/// `EngineOwner.syncOnce` reads the store on a wall-clock poll; a server-quirk case instead wakes on the writer's own
/// change feed (backbone 2.5) and reads the store once after each commit, so it ends at the commit that made the
/// condition true however fast the machine is, and a case the engine never satisfies is left to the runner's
/// no-progress watchdog instead of a deadline, which names the wait (`PendingWaits`).
extension EngineOwner {
    /// Runs one engine on a fresh stop until a commit leaves the store where `condition` holds (`what` names it to a
    /// hang report), then stops it as a terminating process would; throws `CommittedSyncFailure.engineEnded` when the
    /// engine ends first.
    func syncUntilCommitted(
        _ what: String, where condition: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Bool
    ) async throws {
        let subscription = feed.subscribeToEveryCommit()
        let stop = SyncStopSwitch()
        let engine = SyncEngine(parts: parts(), stop: stop)
        let run = Task { () async throws -> SyncStopReason in try await engine.run() }
        let reached = try await PendingWaits.shared.awaiting("Alice's sync engine commits: \(what)") { () async throws -> CommittedSyncEnd in
            try await withThrowingTaskGroup(of: CommittedSyncEnd.self) { group in
                group.addTask {
                    for await _ in subscription.wakeups {
                        _ = subscription.drain()
                        if try await read(condition) {
                            return .reached
                        }
                    }
                    return .feedEnded
                }
                group.addTask {
                    _ = await run.result
                    return .engineEnded
                }
                let first = try await group.next() ?? .feedEnded
                stop.request(.terminating)
                group.cancelAll()
                return first
            }
        }
        _ = try await run.value
        guard reached == .reached else {
            throw CommittedSyncFailure.engineEnded
        }
    }
}

/// What ended a `syncUntilCommitted(_:where:)`.
private enum CommittedSyncEnd: Sendable, Equatable {
    /// A commit made the condition true.
    case reached
    /// The engine returned before any commit did.
    case engineEnded
    /// The change feed ended, which only a released writer makes happen.
    case feedEnded
}

/// Why `syncUntilCommitted(_:where:)` failed.
enum CommittedSyncFailure: Error, Equatable {
    /// The engine stopped (or the feed ended) before a commit made the condition true.
    case engineEnded
}
