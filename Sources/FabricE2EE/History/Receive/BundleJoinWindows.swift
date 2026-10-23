package import FabricCore
package import FabricStore
internal import FabricWork

/// The joins that may still let a history bundle be imported (EI 1.30, spec "Receiving a key bundle event"): each
/// join of this account from an invite, recorded when DC reports it (`HistoryBundles.joined`) and kept for 24 hours
/// of the homeserver's clock, so a bundle from the same inviter that arrives after the join is imported as the spec
/// says, even across restarts.
///
/// DC forgets an invite's inviter once the join replaces the invite (the `room_invite` row is deleted), so EI keeps
/// the record itself, as durable marks of `e2ee.importBundle` (`job_mark`, DC 5.1): the item names the room and the
/// inviter, and the priority is the join's time in milliseconds, so the oldest windows come first and the import
/// job removes them once they closed. A later join from the same inviter replaces the earlier record.
///
/// ```swift
/// try BundleJoinWindows.record(room, inviter: alice, at: joinedAt, in: &txn)          // DC: invite → join
/// if case .joined(let at) = try BundleJoinWindows.join(room, inviter: alice, in: txn) { ... }   // a later bundle
/// ```
package enum BundleJoinWindows {
    /// The job whose marks hold the windows: the import job, which removes the closed ones.
    static var job: JobName { ImportBundleJob.name }
    /// The most records one lookup reads: far more joins than an account makes in a day, which is how long a
    /// record lives while the app runs (the agent does not import, so its store keeps them until the app does).
    static let lookupLimit = 4_096
    /// The most closed records one expiry chunk removes.
    static let expiryChunk = 500

    /// Records that this account joined `room` from `inviter`'s invite at `at`, replacing an earlier record of the
    /// same pair.
    package static func record(_ room: RoomId, inviter: UserId, at: ServerInstant, in txn: inout WriteTransaction) throws(StoreFailure) {
        let item = item(room: room, inviter: inviter)
        try JobMarks.remove(job: job, item: item, in: &txn)
        try JobMarks.add(job: job, item: item, priority: MarkPriority(at.milliseconds), in: &txn)
    }

    /// The recorded join of `room` from `inviter`'s invite, if one is held.
    package static func join(_ room: RoomId, inviter: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RecordedJoin {
        let item = item(room: room, inviter: inviter)
        guard let mark = try JobMarks.next(job: job, limit: lookupLimit, in: txn).first(where: { $0.item == item }) else {
            return .notRecorded
        }
        return .joined(at: ServerInstant(milliseconds: mark.priority.value))
    }

    /// Whether a record older than `cutoff` is held (the import job's expiry chunk).
    static func hasClosed(before cutoff: ServerInstant, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard let oldest = try JobMarks.next(job: job, limit: 1, in: snapshot).first else {
            return false
        }
        return oldest.priority.value < cutoff.milliseconds
    }

    /// Removes up to `expiryChunk` records older than `cutoff`; returns how many it removed.
    static func removeClosed(before cutoff: ServerInstant, in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        let closed = try JobMarks.next(job: job, limit: expiryChunk, in: txn).prefix { $0.priority.value < cutoff.milliseconds }
        for mark in closed {
            try JobMarks.remove(job: job, item: mark.item, in: &txn)
        }
        return closed.count
    }

    /// The mark item of a pair: both identifiers' UTF-8 bytes with a zero byte between (an identifier never holds one).
    private static func item(room: RoomId, inviter: UserId) -> [UInt8] {
        Array(room.rawValue.utf8) + [0] + Array(inviter.rawValue.utf8)
    }
}

/// What the store recorded about a join from one inviter's invite (EI 1.30).
package enum RecordedJoin: Sendable, Equatable {
    /// No such join in the last 24 hours (or none recorded).
    case notRecorded
    /// This account joined from the inviter's invite at this time, by the homeserver's clock.
    case joined(at: ServerInstant)
}
