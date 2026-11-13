package import FabricCore
package import FabricRuntime
package import FabricSync
internal import Synchronization

/// The stream standing of each account (ES 1.8.3; DC 6.3, STARTUP-06; CR-W13-169): the freshness every list and
/// timeline renders (`live`, `catchingUp`, `offline` or `neverLoaded`), and beside it why a stream may not be current,
/// which the footer's lines and W14.4's server-trouble mark read (`standing(of:)`: the homeserver answering, in
/// trouble, unreachable, or no path).
///
/// The app's composition gives the board to the runtime as its `FreshnessReporting` (`AppProcess`): each owner's
/// `AccountFreshness` reports the sync engine's freshness with the path, the engine's server trouble and the
/// coordinator's reach of the homeserver folded in (CR-W13-164, CR-W13-169). Before the first frame the composition
/// seeds each opened account with what its store alone shows (`seed(_:for:)`, `StoredStream`), so a loaded account
/// reads `catchingUp` until its runtime reports. Models read the board when they apply, so a page and its freshness
/// label are shown together. An account nothing was reported or seeded for reads `neverLoaded`, never a made-up
/// `live`. The wakeups are tracked streams (backbone 3.7, CR-W13-41), so a model's listener parked on one is idle to a
/// manual clock.
///
/// ```swift
/// board.seed(stream, for: account)                       // the composition, from the store, before the first frame
/// board.report(.answering(.live), for: account)           // the account's owner, through RuntimeEnvironment.freshness
/// model.freshness                                          // read by the view
/// board.standing(of: account)                              // read by the footer: which offline line, server trouble
/// ```
nonisolated package final class FreshnessBoard: FreshnessReporting {
    /// The reported standings and their watchers.
    private let state = Mutex(BoardState())

    /// A board that knows nothing yet.
    package init() {}

    /// The freshness of `account`; an account nothing was reported for is `neverLoaded` until its owner reports.
    package func freshness(of account: AccountKey) -> StreamFreshness {
        standing(of: account).freshness
    }

    /// The standing of `account`; an account nothing was reported for is answering and `neverLoaded` until its owner
    /// reports.
    package func standing(of account: AccountKey) -> StreamStanding {
        state.withLock { $0.reported[account] ?? .answering(.neverLoaded) }
    }

    /// Records `standing` for `account` and wakes its watchers.
    package func report(_ standing: StreamStanding, for account: AccountKey) {
        let watchers = state.withLock { state -> [TrackedStream<Void>.Continuation] in
            guard state.reported[account] != standing else {
                return []
            }
            state.reported[account] = standing
            return Array(state.watchers[account, default: [:]].values)
        }
        for watcher in watchers {
            watcher.yield(())
        }
    }

    /// The standing of `account`'s room snapshots; `fetching` until the bootstrap job reports otherwise.
    package func bootstrap(of account: AccountKey) -> BootstrapStanding {
        state.withLock { $0.bootstrap[account] ?? .fetching }
    }

    /// Records `bootstrap` for `account` and wakes its watchers.
    package func report(_ bootstrap: BootstrapStanding, for account: AccountKey) {
        let watchers = state.withLock { state -> [TrackedStream<Void>.Continuation] in
            guard state.bootstrap[account, default: .fetching] != bootstrap else {
                return []
            }
            state.bootstrap[account] = bootstrap
            return Array(state.watchers[account, default: [:]].values)
        }
        for watcher in watchers {
            watcher.yield(())
        }
    }

    /// Records what `stored`, `account`'s store, alone shows (`neverLoaded`, or `catchingUp` since the commit it was read
    /// at), only while nothing was recorded for the account: the composition's seed when it opens the account's
    /// session, so a session opened after the account's runtime reported (a second account, a sign-in while the runtime
    /// runs) never puts the store's older view over the runtime's. A store says nothing of the network, so the seed is
    /// an answering standing.
    package func seed(_ stored: StoredStream, for account: AccountKey) {
        let watchers = state.withLock { state -> [TrackedStream<Void>.Continuation] in
            guard case .none = state.reported[account] else {
                return []
            }
            state.reported[account] = .answering(ReachableFreshness(stored))
            return Array(state.watchers[account, default: [:]].values)
        }
        for watcher in watchers {
            watcher.yield(())
        }
    }

    /// Wakeups after each change of `account`'s standing, buffering at most one.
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
    /// The reported standing per account.
    var reported: [AccountKey: StreamStanding] = [:]
    /// The reported standing of the room snapshots per account.
    var bootstrap: [AccountKey: BootstrapStanding] = [:]
    /// Watchers per account by number.
    var watchers: [AccountKey: [UInt64: TrackedStream<Void>.Continuation]] = [:]
    /// The number of the last watcher.
    var lastWatcher: UInt64 = 0
}
