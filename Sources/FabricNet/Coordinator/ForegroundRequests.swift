package import FabricAPI
package import FabricCore
internal import Synchronization

/// The app's own requests that a background history fetch steps aside for (`docs/research/search-coverage.md` 2.2):
/// per scope, every request of priority `visible` or `userInitiated` from its admission to its answer (what the person
/// reads, sends or waits for), and a `/sync` while it waits at admission (the live connection's long poll is always on
/// the wire, so only its wait for a slot or a pause counts).
///
/// `untilQuiet(_:)` returns once none is counted for the scope: at once when none is, else when the last one ends. Its
/// wait is a tracked wait (backbone 3.7), so a manual clock sees the waiting fetch as idle, and it ends with `false` when
/// the waiting task is cancelled.
///
/// ```swift
/// _ = await coordinator.untilForegroundQuiet(.account(key))   // then send the fetch's next page
/// ```
final class ForegroundRequests: Sendable {
    /// Counts per scope and the waiting fetches.
    private let state = Mutex(ForegroundState())

    /// No request counted.
    init() {}

    /// Whether `priority` of `rateClass` is the app's own foreground work for the whole of its life.
    static func counts(_ priority: RequestPriority, of rateClass: RateClass) -> Bool {
        rateClass != .sync && priority >= .visible
    }

    /// Counts one more request of `scope`.
    func enter(_ scope: RequestScope) {
        state.withLock { $0.counts[scope, default: 0] += 1 }
    }

    /// Counts one fewer; when none is left, resumes every fetch waiting on `scope`.
    func leave(_ scope: RequestScope) {
        let resumers = state.withLock { state -> [TrackedResumer<Bool, Never>] in
            let left = (state.counts[scope] ?? 1) - 1
            guard left <= 0 else {
                state.counts[scope] = left
                return []
            }
            state.counts[scope] = nil
            let ready = state.waiters.filter { $0.value.scope == scope }
            for key in ready.keys {
                state.waiters[key] = nil
            }
            return ready.keys.sorted().compactMap { ready[$0]?.resumer }
        }
        for resumer in resumers {
            _ = resumer.resume(returning: true)
        }
    }

    /// The requests counted for `scope` now.
    func count(of scope: RequestScope) -> Int {
        state.withLock { $0.counts[scope] ?? 0 }
    }

    /// Returns `true` once no request of `scope` is counted, `false` when the calling task is cancelled first.
    func untilQuiet(_ scope: RequestScope) async -> Bool {
        let id = state.withLock { state -> Int in
            state.nextWaiter &+= 1
            return state.nextWaiter
        }
        return await withTaskCancellationHandler {
            await TrackedContinuation.wait(endingOnCancelWith: false) { (resumer: TrackedResumer<Bool, Never>) in
                let quiet = state.withLock { state -> Bool in
                    guard (state.counts[scope] ?? 0) > 0 else {
                        return true
                    }
                    state.waiters[id] = ForegroundWaiter(scope: scope, resumer: resumer)
                    return false
                }
                if quiet {
                    _ = resumer.resume(returning: true)
                }
            }
        } onCancel: {
            let removed = state.withLock { $0.waiters.removeValue(forKey: id) }
            _ = removed?.resumer.resume(returning: false)
        }
    }
}

/// The counts and the waiters.
private struct ForegroundState {
    /// Foreground requests per scope; absent means none.
    var counts: [RequestScope: Int] = [:]
    /// Fetches waiting for a scope to be quiet, by their number.
    var waiters: [Int: ForegroundWaiter] = [:]
    /// The last waiter number given.
    var nextWaiter = 0
}

/// One fetch waiting for quiet.
private struct ForegroundWaiter {
    /// The scope it waits on.
    let scope: RequestScope
    /// Its tracked wait.
    let resumer: TrackedResumer<Bool, Never>
}
