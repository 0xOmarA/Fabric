package import FabricCore
package import FabricSync
internal import Synchronization

/// The stream freshness of each account as every list and timeline renders it (ES 1.8.3; DC 6.3, STARTUP-06):
/// `live`, `catchingUp`, `offline` or `neverLoaded`.
///
/// The sync engine reports freshness to its `SyncObserver`; the app's composition root forwards those reports
/// here, and models read the board when they apply, so a page and its freshness label are shown together. An
/// account nothing was reported for reads `neverLoaded`, never a made-up `live`. The wakeups are tracked streams
/// (backbone 3.7, CR-W13-41), so a model's listener parked on one is idle to a manual clock.
///
/// ```swift
/// board.report(.catchingUp(since: seq), for: account)    // from the engine's observer
/// model.freshness                                          // read by the view
/// ```
nonisolated package final class FreshnessBoard: Sendable {
    /// The reported freshness and its watchers.
    private let state = Mutex(BoardState())

    /// A board that knows nothing yet.
    package init() {}

    /// The freshness of `account`; an account nothing was reported for is `neverLoaded` until its owner reports.
    package func freshness(of account: AccountKey) -> StreamFreshness {
        state.withLock { $0.reported[account] ?? .neverLoaded }
    }

    /// Records `freshness` for `account` and wakes its watchers.
    package func report(_ freshness: StreamFreshness, for account: AccountKey) {
        let watchers = state.withLock { state -> [TrackedStream<Void>.Continuation] in
            guard state.reported[account] != freshness else {
                return []
            }
            state.reported[account] = freshness
            return Array(state.watchers[account, default: [:]].values)
        }
        for watcher in watchers {
            watcher.yield(())
        }
    }

    /// Wakeups after each change of `account`'s freshness, buffering at most one.
    package func changes(of account: AccountKey) -> TrackedStream<Void> {
        let pair = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let continuation = pair.continuation
        let number = state.withLock { state in
            state.lastWatcher &+= 1
            state.watchers[account, default: [:]][state.lastWatcher] = continuation
            return state.lastWatcher
        }
        continuation.onTermination = { [weak self] _ in
            self?.forget(number, of: account)
        }
        return pair.stream
    }

    /// Removes a watcher whose stream ended.
    private func forget(_ number: UInt64, of account: AccountKey) {
        state.withLock { _ = $0.watchers[account]?.removeValue(forKey: number) }
    }
}

/// The board's mutable state.
nonisolated private struct BoardState: Sendable {
    /// The reported freshness per account.
    var reported: [AccountKey: StreamFreshness] = [:]
    /// Watchers per account by number.
    var watchers: [AccountKey: [UInt64: TrackedStream<Void>.Continuation]] = [:]
    /// The number of the last watcher.
    var lastWatcher: UInt64 = 0
}
