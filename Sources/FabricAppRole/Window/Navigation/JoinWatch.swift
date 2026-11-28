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
/// A knock (the directory's Ask to Join) is followed the same way until the store shows the account's membership
/// `knock`, or `join` when the room let the user straight in.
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
        switch await follow(intent, in: room, known: known, until: .join) {
        case .reached: .joined
        case .refused(let refusal): .refused(refusal)
        case .stoppedWaiting: .stoppedWaiting
        }
    }

    /// How the knock intent `intent` of `room` ended, `known` as for a join: knocked once the store shows the account's
    /// membership `knock`, joined when it shows `join` (a room that let the user straight in); `stoppedWaiting` when the
    /// calling task is cancelled first (the queued knock still completes by itself).
    package func knockEnd(of intent: IntentID, in room: RoomId, known: KnownGuestAccess) async -> KnockWatchEnd {
        switch await follow(intent, in: room, known: known, until: .knock) {
        case .reached(.joined): .joined
        case .reached(.knocked): .knocked
        case .refused(let refusal): .refused(refusal)
        case .stoppedWaiting: .stoppedWaiting
        }
    }

    /// Reads the request `intent` of `room` again at each commit until the store shows a membership `request` waits
    /// for, the intent failed, or the calling task is cancelled.
    private func follow(_ intent: IntentID, in room: RoomId, known: KnownGuestAccess, until request: WatchedRequest) async -> WatchProgress {
        let subscription = feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while !Task.isCancelled {
            switch await read(intent, in: room, known: known, until: request) {
            case .reached(let membership): return .reached(membership)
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

    /// Where the request stands in the store now.
    private func read(_ intent: IntentID, in room: RoomId, known: KnownGuestAccess, until request: WatchedRequest) async -> JoinProgress {
        let own = own
        let access = access
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> JoinProgress in
                switch (request, try RoomFacts(account: own).ownMembership(of: room, in: snapshot)) {
                case (.join, .known(.joined)), (.knock, .known(.joined)): return .reached(.joined)
                case (.knock, .known(.knocked)): return .reached(.knocked)
                case (.join, _), (.knock, _): break
                }
                guard case .found(let header) = try IntentRecords.header(of: intent, in: snapshot), header.state == .failed,
                    case .known(let reason) = header.terminalReason
                else {
                    return .running
                }
                return .refused(
                    try JoinRefusals.refusal(
                        of: FailedJoin(intent: intent, reason: reason, limit: header.refusalLimit), in: room, own: own, access: access, known: known,
                        snapshot: snapshot))
            }.value
        } catch {
            Log.ui.error("a join could not be read: \(cases: error)")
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

/// How a watched knock ended.
nonisolated package enum KnockWatchEnd: Sendable, Equatable {
    /// The store shows the account's membership `knock`: the request reached the room.
    case knocked
    /// The store shows the account joined: the room let the user straight in.
    case joined
    /// The server refused it.
    case refused(JoinRefusal)
    /// Nobody waits any more; the queued knock still completes by itself.
    case stoppedWaiting
}

/// The request a watch follows.
nonisolated private enum WatchedRequest: Sendable {
    /// A join, which ends at membership `join`.
    case join
    /// A knock, which ends at membership `knock` or `join`.
    case knock
}

/// The membership a watched request waited for.
nonisolated private enum ReachedMembership: Sendable {
    /// Joined.
    case joined
    /// Knocked.
    case knocked
}

/// How a watch ended.
nonisolated private enum WatchProgress: Sendable {
    /// The store shows the membership the request waited for.
    case reached(ReachedMembership)
    /// Refused.
    case refused(JoinRefusal)
    /// Nobody waits any more.
    case stoppedWaiting
}

/// Where a watched request stands.
nonisolated private enum JoinProgress: Sendable {
    /// The store shows the membership the request waited for.
    case reached(ReachedMembership)
    /// Refused.
    case refused(JoinRefusal)
    /// Not imported yet, running, or retrying.
    case running
}
