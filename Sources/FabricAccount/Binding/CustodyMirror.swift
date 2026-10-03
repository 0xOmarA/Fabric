package import FabricCore
package import FabricStore
internal import os
internal import Synchronization

/// The owner's lease-scoped mirror of the custody watermark into the Keychain item (EI 1.7, DC 12.2, 15).
///
/// Every outbound crypto output records the watermark of the transaction that produced it, and its remote step
/// (the room-event `PUT`, the to-device `PUT`, the key upload) first awaits `ensure(atLeast:)`, so nothing an
/// outbound crypto step produced leaves the process before the Keychain records that the store reached that
/// point. Concurrent callers share one write: the first caller writes the newest committed watermark, and
/// everyone whose watermark it covers resumes when it lands. The post-commit hook (`follow(_:)` over the change
/// feed) starts the write right after a commit that advanced the watermark, so the wait normally costs nothing.
///
/// If the keychain cannot be written, `state` turns `unavailable` and stays so until the next successful write;
/// `ensure(atLeast:)` then waits without writing anything and without parking: it resumes by itself on session
/// unlock or wake (`retry(after:)`, driven by PN's system events), on the user's "Allow access", on the
/// custodian's late answer and on the next commit (attack R3-INTEGRITY-11). The freezing step of an encrypted
/// send checks `state` among its readiness conditions, so nothing is frozen while the mirror is unavailable.
///
/// Constructed only from the account's `FencedWriter` (proof of ownership, backbone 3.4) and torn down with
/// `finish()`, which lets an in-flight write complete before the writer closes, so two processes never write
/// the mirror at once (backbone 3.3).
///
/// ```swift
/// let mirror = CustodyMirror(lease: writer, identity: identity, watermarks: StoreWatermarkSource(readers: readers), maintainer: custodian.maintainer)
/// // in the transmit step's readiness wait:
/// guard case .mirrored = await mirror.ensure(atLeast: frozen.watermark) else { return }
/// ```
package actor CustodyMirror {
    /// The account whose item is mirrored.
    package nonisolated let account: AccountKey
    /// The store the item must name, and the key check its key must match.
    private let store: MirroredStore
    /// The committed watermark.
    private let watermarks: any WatermarkSource
    /// The Keychain capability.
    private let maintainer: SealingKeyMaintainer
    /// The highest watermark the item is known to record.
    private var mirrored: CustodyWatermark
    /// The highest watermark any caller or commit asked for.
    private var wanted: CustodyWatermark
    /// Whether a write is in flight.
    private var activity = MirrorActivity.idle
    /// The last write's outcome.
    private var current = MirrorState.writable
    /// Whether the lease is still held.
    private var phase = MirrorPhase.active
    /// Callers waiting for the next change.
    private nonisolated let waiters = ChangeWaiters()
    /// State changes, for the outgoing-message echo.
    private nonisolated let changes = Broadcast<MirrorState>()

    /// The mirror of the store `lease` owns, starting from what the custody check found.
    package init(
        lease: FencedWriter, identity: BoundIdentity, watermarks: any WatermarkSource, maintainer: SealingKeyMaintainer
    ) {
        account = lease.store.account
        store = identity.mirroredStore
        self.watermarks = watermarks
        self.maintainer = maintainer
        mirrored = identity.keychainWatermark
        wanted = identity.keychainWatermark
    }

    /// `writable`, or why the last write failed, until the next success.
    package var state: MirrorState { current }

    /// The states from now on, each time the state changes.
    package nonisolated func stateChanges() -> AsyncStream<MirrorState> {
        changes.subscribe()
    }

    /// Returns once the item records `watermark` or more: a readiness wait that writes nothing while the
    /// keychain is unavailable and is never a park. Returns `.leaseEnded` once `finish()` ran and `.cancelled`
    /// when the calling task is cancelled; the caller then issues nothing.
    package func ensure(atLeast watermark: CustodyWatermark) async -> MirrorWait {
        wanted = max(wanted, watermark)
        while true {
            if mirrored >= watermark {
                return .mirrored(mirrored)
            }
            switch phase {
            case .finishing, .finished: return .leaseEnded
            case .active: break
            }
            if Task.isCancelled {
                return .cancelled
            }
            switch (activity, current) {
            case (.idle, .writable): await writeWanted()
            case (.writing, _), (.idle, .unavailable), (.idle, .itemLost): await nextChange()
            }
        }
    }

    /// The post-commit hook: writes the newest committed watermark if the item is behind it. A commit is also a
    /// retry trigger while the mirror is unavailable.
    package func commitObserved() async {
        switch await watermarks.committedWatermark() {
        case .committed(let committed): wanted = max(wanted, committed)
        case .failed: return
        }
        guard case .active = phase, case .idle = activity, wanted > mirrored else {
            return
        }
        await writeWanted()
    }

    /// Runs the post-commit hook after every commit of `feed` until the calling task is cancelled or the lease
    /// ends.
    package func follow(_ feed: ChangeFeed) async {
        let subscription = feed.subscribeToEveryCommit()
        for await _ in subscription.wakeups {
            _ = subscription.drain()
            await commitObserved()
            if case .finished = phase {
                return
            }
        }
    }

    /// Retries an unavailable mirror on one of the events EI 1.7 names; a writable mirror with nothing to write
    /// ignores it.
    package func retry(after cause: MirrorRetryCause) async {
        guard case .active = phase, case .idle = activity else {
            return
        }
        Log.identity.info("custody mirror retry: \(cause.name, privacy: .public)")
        if case .committed(let committed) = await watermarks.committedWatermark() {
            wanted = max(wanted, committed)
        }
        guard case .idle = activity, wanted > mirrored else {
            return
        }
        await writeWanted()
    }

    /// Ends the mirror with its lease: an in-flight write finishes first, then every waiter returns
    /// `.leaseEnded`. The owner calls it before closing the writer (backbone 3.3, PN 1.3.2).
    ///
    /// Waiting for `activity` alone is not enough: a write whose deadline passed, or whose caller was
    /// cancelled, leaves `activity` idle while its Keychain job still runs (or waits) on the item's thread, so
    /// the maintainer settles those jobs too before the mirror reports the lease ended.
    package func finish() async {
        phase = .finishing
        while case .writing = activity {
            await nextChange()
        }
        await maintainer.settleWatermarkWrites(for: account)
        phase = .finished
        wakeWaiters()
    }

    /// Writes `wanted` (raised to the newest committed watermark) until the item covers it or a write fails.
    private func writeWanted() async {
        activity = .writing
        defer {
            activity = .idle
            wakeWaiters()
        }
        while wanted > mirrored, case .active = phase {
            if case .committed(let committed) = await watermarks.committedWatermark() {
                wanted = max(wanted, committed)
            }
            let target = wanted
            do {
                let write = try await maintainer.recordWatermark(target, for: account, store: store)
                mirrored = max(mirrored, write.recorded)
                update(.writable)
            } catch {
                switch Self.state(after: error) {
                case .failed(let state):
                    Log.identity.notice("custody mirror write failed; outbound remote steps wait")
                    update(state)
                case .unknown:
                    Log.identity.info("custody mirror write abandoned by a cancelled task; state kept")
                }
                return
            }
        }
    }

    /// Records a new state and announces it when it changed.
    private func update(_ state: MirrorState) {
        guard state != current else {
            return
        }
        current = state
        changes.send(state)
    }

    /// Waits until the next write ends, a retry runs or the lease ends; a cancelled caller returns at once.
    private func nextChange() async {
        await waiters.wait()
    }

    /// Resumes every waiter so each re-evaluates.
    private func wakeWaiters() {
        waiters.wakeAll()
    }

    /// The mirror state a failed write leaves, or `unknown` when the writing task was cancelled before the
    /// keychain answered and nothing was learnt about it.
    private static func state(after failure: MirrorWriteFailure) -> WriteOutcome {
        switch failure {
        case .unavailable(let reason): .failed(.unavailable(reason))
        case .itemLost(let loss): .failed(.itemLost(loss))
        case .cancelled: .unknown
        }
    }
}

/// Whether the mirror can be written (EI 1.7 `CustodyMirror.state`).
///
/// EI 1.7 names `writable` and `unavailable`; `itemLost` is added because an item that vanished or was
/// overwritten mid-lease is not a locked keychain (C6: absent is never collapsed into unavailable), though it
/// holds outbound steps the same way and is reported to the custody check.
package enum MirrorState: Sendable, Equatable {
    /// The last write succeeded (or none failed yet).
    case writable
    /// The last write failed because the keychain could not answer; outbound remote steps wait.
    case unavailable(Unavailability)
    /// The item is gone or no longer names this store; outbound remote steps wait for the custody check.
    case itemLost(KeyLoss)
}

/// How `ensure(atLeast:)` ended.
package enum MirrorWait: Sendable, Equatable {
    /// The item records this watermark, at least the one asked for.
    case mirrored(CustodyWatermark)
    /// The lease ended; the caller is no longer owner and issues nothing.
    case leaseEnded
    /// The calling task was cancelled.
    case cancelled
}

/// The events that retry an unavailable mirror (EI 1.7; there is no timer loop).
package enum MirrorRetryCause: Sendable, Equatable {
    /// The user's session was unlocked (`NSWorkspace` session notification, PN `SystemEvents`).
    case sessionUnlocked
    /// The Mac woke.
    case wake
    /// The user chose "Allow access".
    case userAllowedAccess
    /// The custodian's outstanding call answered after its deadline.
    case lateKeychainAnswer

    /// The case name, for logs.
    var name: String {
        switch self {
        case .sessionUnlocked: "sessionUnlocked"
        case .wake: "wake"
        case .userAllowedAccess: "userAllowedAccess"
        case .lateKeychainAnswer: "lateKeychainAnswer"
        }
    }
}

/// The callers of a mirror waiting for its next change, kept outside the actor so a cancelled caller is
/// released synchronously from its cancellation handler.
private final class ChangeWaiters: Sendable {
    /// The waiting continuations by ticket, and the next ticket.
    private let state = Mutex(WaiterTable())

    /// No waiters yet.
    init() {}

    /// Waits for the next `wakeAll()`, or returns when the calling task is cancelled.
    func wait() async {
        let ticket = state.withLock { table -> Int in
            table.next += 1
            return table.next
        }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let admitted = state.withLock { table -> Bool in
                    guard !Task.isCancelled else {
                        return false
                    }
                    table.waiting[ticket] = continuation
                    return true
                }
                if !admitted {
                    continuation.resume()
                }
            }
        } onCancel: {
            state.withLock { $0.waiting.removeValue(forKey: ticket) }?.resume()
        }
    }

    /// Resumes every waiter.
    func wakeAll() {
        let resumed = state.withLock { table -> [CheckedContinuation<Void, Never>] in
            defer { table.waiting.removeAll() }
            return Array(table.waiting.values)
        }
        resumed.forEach { $0.resume() }
    }
}

/// The table of `ChangeWaiters`.
private struct WaiterTable {
    /// The waiting continuations by ticket.
    var waiting: [Int: CheckedContinuation<Void, Never>] = [:]
    /// The last ticket handed out.
    var next = 0
}

/// What a failed mirror write says about the keychain.
private enum WriteOutcome {
    /// The keychain answered, or its deadline passed; the mirror takes this state.
    case failed(MirrorState)
    /// The writing task was cancelled first; the mirror keeps its state, and a waiter whose watermark is still
    /// uncovered starts the next write when it is woken.
    case unknown
}

/// Whether a mirror write is in flight.
private enum MirrorActivity {
    /// No write.
    case idle
    /// A write is in flight.
    case writing
}

/// Whether the mirror's lease is held.
private enum MirrorPhase {
    /// The lease is held.
    case active
    /// `finish()` waits for the in-flight write.
    case finishing
    /// The lease ended.
    case finished
}
