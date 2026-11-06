internal import FabricCore
internal import FabricStore
internal import Synchronization

/// The change-feed watches of sends whose `prepareShares` waits (DC 12.4; EI 1.17): the step opens one inside the
/// transaction that records its wait (`SendStage.sharing(since:)`), before that transaction commits, and the readiness
/// wait that follows takes it. The intents the step issues (the device-list queries, the Olm-session claims) often
/// record their answers before the engine schedules the send again; a subscription opened only by the wait missed those
/// commits, and the send sat until EI's recheck time (up to 10 s) although the commit it waited for had come. A watch
/// opened before the commit sees every commit after it, so the wait ends on the first relevant commit later than
/// `since` whenever it came.
///
/// A watch lives from the step's transaction to the next readiness wait of the same send in this process, which every
/// step's readiness takes first; a send that never waits again (cancelled in between, a lease that ended) keeps its
/// watch until the account's composition ends, and a later `open` for the same send replaces it.
///
/// ```swift
/// context.shareWatches.open(for: payload.transaction, on: context.feed)   // inside prepareShares' transaction
/// let watch = context.shareWatches.take(for: payload.transaction)       // first thing of the next readiness wait
/// ```
final class ShareWaitWatches: Sendable {
    /// The open watches by the send's transaction ID.
    private let watches = Mutex<[TransactionId: ChangeSubscription]>([:])

    /// No watches.
    init() {}

    /// Opens a watch of every commit of `feed` for the send of `transaction`, replacing one it had.
    func open(for transaction: TransactionId, on feed: ChangeFeed) {
        let subscription = feed.subscribeToEveryCommit()
        // The replaced watch leaves the feed when this returns, outside the lock.
        let replaced = watches.withLock { $0.updateValue(subscription, forKey: transaction) }
        withExtendedLifetime(replaced) {}
    }

    /// The watch of the send of `transaction`, removed; absent when its last step opened none in this process.
    func take(for transaction: TransactionId) -> ChangeSubscription? {
        watches.withLock { $0.removeValue(forKey: transaction) }
    }
}
