package import FabricAPI
package import FabricCore
package import FabricPresentation
package import FabricStore
package import FabricSync
internal import FabricWork
internal import os

/// Follows one join the window queued (a link, the directory, `/join`) until the store shows the account joined or the
/// join failed for good, and reads the refusal's reason for the account's access (ES 1.4.7, DC 9.10): a guest's 403 is
/// worded from what the account knows of the room, which a link's preview or the directory's `guest_can_join` adds to.
///
/// Each commit the account's feed carries reads the intent again, so the answer comes with the commit that made it,
/// whichever process owns the store.
///
/// ```swift
/// switch await JoinWatch(readers: readers, feed: feed, own: me, access: .guest).end(of: intent, in: room, known: .otherOrUnknown) { ... }
/// ```
nonisolated package struct JoinWatch: Sendable {
    /// The account's reader pool.
    private let readers: ReaderPool
    /// The account's UI feed.
    private let feed: ChangeFeed
    /// The account's user.
    private let own: UserId
    /// The account's token access, which words a refusal.
    private let access: TokenAccess

    /// A watch over `readers` and `feed` for the account of `own` whose token is of `access`.
    package init(readers: ReaderPool, feed: ChangeFeed, own: UserId, access: TokenAccess) {
        self.readers = readers
        self.feed = feed
        self.own = own
        self.access = access
    }

    /// How the join intent `intent` of `room` ended, `known` adding what a source outside the store said of the room's
    /// guest access; `stoppedWaiting` when the calling task is cancelled first (the queued join still completes by itself).
    package func end(of intent: IntentID, in room: RoomId, known: KnownGuestAccess) async -> JoinWatchEnd {
        let subscription = feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while !Task.isCancelled {
            switch await read(intent, in: room, known: known) {
            case .joined: return .joined
            case .refused(let refusal): return .refused(refusal)
            case .running: break
            }
            guard await wakeups.next() != nil else {
                break
            }
            _ = subscription.drain()
        }
        return .stoppedWaiting
    }

    /// Where the join stands in the store now.
    private func read(_ intent: IntentID, in room: RoomId, known: KnownGuestAccess) async -> JoinProgress {
        let own = own
        let access = access
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> JoinProgress in
                if case .known(.joined) = try RoomFacts(account: own).ownMembership(of: room, in: snapshot) {
                    return .joined
                }
                guard case .found(let header) = try IntentRecords.header(of: intent, in: snapshot), header.state == .failed,
                    case .known(let reason) = header.terminalReason
                else {
                    return .running
                }
                return .refused(
                    try JoinRefusals.refusal(
                        of: FailedJoin(intent: intent, reason: reason), in: room, own: own, access: access, known: known, snapshot: snapshot))
            }.value
        } catch {
            Log.ui.error("a join could not be read: \(String(describing: error), privacy: .public)")
            return .running
        }
    }
}

/// How a watched join ended.
nonisolated package enum JoinWatchEnd: Sendable, Equatable {
    /// The store shows the account joined.
    case joined
    /// The server refused it.
    case refused(JoinRefusal)
    /// Nobody waits any more; the queued join still completes by itself.
    case stoppedWaiting
}

/// Where a watched join stands.
nonisolated private enum JoinProgress: Sendable {
    /// Joined.
    case joined
    /// Refused.
    case refused(JoinRefusal)
    /// Not imported yet, running, or retrying.
    case running
}
