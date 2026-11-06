internal import FabricCore
internal import FabricStore
internal import FabricWork
internal import Synchronization

/// The watches of sends whose `prepareShares` waits (DC 12.4; EI 1.17; CR-W13-136, CR-W13-138). The intents the step
/// issues (the device-list queries, the Olm-session claims) often record their answers before the engine schedules the
/// send again; a subscription opened only by the readiness wait missed those commits, and the send sat until EI's recheck
/// time (up to 10 s) although the commit it waited for had come. So the step opens the send's watch inside the
/// transaction that records its wait (`SendStage.sharing(since:)`), before that transaction commits, and the readiness
/// wait that follows ends at once when a relevant commit later than `since` came in between.
///
/// A watch is a `CommitLatch` set by the first commit later than `since` that changed more than outgoing rows of rooms
/// (`SendReadiness.relevant(_:)`): it keeps that one fact and no record, however many commits come before the wait looks,
/// and the commits of other waiting sends' reruns (outgoing rows only) never set it.
///
/// A watch lives from the step's transaction until the send leaves its waiting share step, and no longer:
///
/// | The send | Ends the watch |
/// |----------|----------------|
/// | waits for its shares | the wait (`latch(for:since:readers:)`, then `finished(_:of:)` when it ends) |
/// | is cancelled, dismissed, redacted or edited by the user | `QueueEditing`, in the import transaction (`release(for:)`) |
/// | fails | `SendRoomEventKind.failing` (`release(for:)`) |
/// | waits at another step or another `since` (the opening transaction did not commit) | its next readiness wait |
/// | ended or parked another way (engine-side supersession, a park for storage) | the next `open` or readiness wait of any send, which sweeps watches whose intent is not pending |
/// | belongs to a lease that ended | the lease's `SendContext` (`OwnerAssembly.sendContext`) goes with it |
///
/// A watch stays registered while its wait runs, so a release ends that wait too. Releasing early is always safe: a wait
/// with no watch runs the step again once, and the step opens a new one.
///
/// ```swift
/// try context.shareWatches.open(for: payload.transaction, intent: record.intent, since: since, on: context.feed, in: txn)
/// let latch = await context.shareWatches.latch(for: payload.transaction, since: since, readers: context.readers)
/// ```
final class ShareWaitWatches: Sendable {
    /// The open watches by the send's transaction ID.
    private let watches = Mutex<[TransactionId: ShareWaitWatch]>([:])

    /// No watches.
    init() {}

    /// Opens the watch of the send of `transaction`, whose intent is `intent`, for the commits later than `since`, its
    /// step's own commit, on `feed`, replacing one it had; first ends the other sends' watches whose intent `txn` no
    /// longer shows pending.
    func open(
        for transaction: TransactionId, intent: IntentID, since: CommitSeq, on feed: ChangeFeed, in txn: borrowing WriteTransaction
    ) throws(StoreFailure) {
        let others = watches.withLock { $0.filter { $0.key != transaction } }
        var ended: [TransactionId: CommitLatch] = [:]
        for (key, watch) in others {
            if !Self.pending(try IntentRecords.header(of: watch.intent, in: txn)) {
                ended[key] = watch.latch
            }
        }
        let latch = feed.latch { record in record.commitSeq > since && SendReadiness.relevant(record) }
        let dropped = watches.withLock { state -> [CommitLatch] in
            var dropped = Self.remove(ended, from: &state)
            if let replaced = state.updateValue(ShareWaitWatch(intent: intent, since: since, latch: latch), forKey: transaction) {
                dropped.append(replaced.latch)
            }
            return dropped
        }
        dropped.forEach { $0.cancel() }
    }

    /// The latch a readiness wait of the send of `transaction` waits on: its watch, when the send's committed stage waits
    /// for shares after `since` and the watch was opened for that commit; `nil` otherwise. A watch for another stage
    /// (`since` absent) or another commit (its opening transaction did not commit) ends here. The watch stays registered
    /// while the wait runs, so a release ends the wait too; the wait hands it back with `finished(_:of:)`. First ends the
    /// other sends' watches whose intent a snapshot no longer shows pending.
    func latch(for transaction: TransactionId, since: CommitSeq?, readers: ReaderPool) async -> CommitLatch? {
        await sweep(except: transaction, readers: readers)
        let claim = watches.withLock { state -> WatchClaim in
            guard let watch = state[transaction] else {
                return .absent
            }
            guard watch.since == since else {
                state[transaction] = nil
                return .ended(watch.latch)
            }
            return .kept(watch.latch)
        }
        switch claim {
        case .absent:
            return nil
        case .ended(let latch):
            latch.cancel()
            return nil
        case .kept(let latch):
            return latch
        }
    }

    /// Ends the watch `latch` of the send of `transaction` once the wait on it ended, unless a release or a later `open`
    /// already replaced it.
    func finished(_ latch: CommitLatch, of transaction: TransactionId) {
        let removed = watches.withLock { state -> CommitLatch? in
            guard state[transaction]?.latch === latch else {
                return nil
            }
            return state.removeValue(forKey: transaction)?.latch
        }
        removed?.cancel()
    }

    /// Ends the watch of the send of `transaction`, and the wait on it if one runs: the send left its waiting share step
    /// (cancelled, dismissed, edited, failed).
    func release(for transaction: TransactionId) {
        let released = watches.withLock { $0.removeValue(forKey: transaction) }
        released?.latch.cancel()
    }

    /// Ends the watches other than `transaction`'s whose intent a snapshot no longer shows pending; a snapshot that cannot
    /// be read leaves them to the next sweep.
    private func sweep(except transaction: TransactionId, readers: ReaderPool) async {
        let others = watches.withLock { $0.filter { $0.key != transaction } }
        guard !others.isEmpty else {
            return
        }
        let ended: [TransactionId: CommitLatch]
        do {
            ended = try await readers.read { snapshot throws(StoreFailure) -> [TransactionId: CommitLatch] in
                var ended: [TransactionId: CommitLatch] = [:]
                for (key, watch) in others {
                    if !Self.pending(try IntentRecords.header(of: watch.intent, in: snapshot)) {
                        ended[key] = watch.latch
                    }
                }
                return ended
            }.value
        } catch {
            return
        }
        let dropped = watches.withLock { Self.remove(ended, from: &$0) }
        dropped.forEach { $0.cancel() }
    }

    /// Removes from `state` each watch of `ended` that is still the same latch, and returns their latches.
    private static func remove(_ ended: [TransactionId: CommitLatch], from state: inout [TransactionId: ShareWaitWatch]) -> [CommitLatch] {
        ended.compactMap { key, latch in
            guard state[key]?.latch === latch else {
                return nil
            }
            return state.removeValue(forKey: key)?.latch
        }
    }

    /// Whether `lookup` shows a pending intent, the only state from which a send runs its share wait again.
    private static func pending(_ lookup: IntentLookup<IntentHeader>) -> Bool {
        guard case .found(let header) = lookup, case .pending = header.state else {
            return false
        }
        return true
    }
}

/// One send's watch.
private struct ShareWaitWatch: Sendable {
    /// The send's intent, which a sweep reads.
    let intent: IntentID
    /// The step's own commit; the latch counts only later ones.
    let since: CommitSeq
    /// Whether a relevant commit later than `since` came.
    let latch: CommitLatch
}

/// What a readiness wait found for its send.
private enum WatchClaim {
    /// No watch.
    case absent
    /// A watch for another stage or commit, removed.
    case ended(CommitLatch)
    /// The watch of this wait, kept registered while the wait runs.
    case kept(CommitLatch)
}
