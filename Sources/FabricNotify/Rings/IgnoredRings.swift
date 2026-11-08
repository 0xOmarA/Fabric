internal import FabricCore
package import FabricStore

/// Why the ring of an incoming call invite meant for someone was suppressed, as the ledger recorded it in the
/// transaction that decided the ring (PN 1.9, `notify_ring_ignored`, CR-W7-21): the spec asks a client that suppresses
/// ringing to still show the invite and annotate that it was ignored (`voip_events.md` "Invitees"), and an invite for
/// another user reads as a call to them.
///
/// The row is written once and never rewritten when the join rule or the push rules change later: it records what
/// happened at the time. Own calls, settled, expired and catch-up invites, and invites that rang, have none; neither
/// have invites from history fetched below the horizon, which the ledger never decided.
///
/// ```swift
/// if let reason = try IgnoredRings.reason(of: invite, in: snapshot) { item = .ignored(media, reason) }
/// ```
package enum IgnoredRings {
    /// The recorded reason for `invite`, or `nil` when its ring was not suppressed for one of these reasons.
    package static func reason(of invite: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> IgnoredRingReason? {
        guard let code = try snapshot.query(IgnoredRingQuery.ofInvite, invite).first else {
            return nil
        }
        guard let reason = IgnoredRingReason(rawValue: code) else {
            throw .corruptRow(RowLocation(module: .notify, column: "notify_ring_ignored.reason", defect: .unknownCode(code)))
        }
        return reason
    }

    /// Records `reason` for `invite` of `room`, unless a reason is recorded already.
    static func record(_ invite: EventNid, room: RoomNid, roomId: RoomId, reason: IgnoredRingReason, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(IgnoredRingWrite.once, Parameters(invite, room, reason), effect: CandidateStore.effect(roomId))
    }
}

/// Why a ring was suppressed (persisted as `notify_ring_ignored.reason`).
package enum IgnoredRingReason: Int64, PersistedCode, CaseIterable, Sendable {
    /// The room's join rule was `public` (`RingDecision.noRing(.publicRoom)`).
    case publicRoom = 1
    /// The push rules were silent for the invite (`.m.rule.call` disabled, or the room muted).
    case silentByRules = 2
    /// The invite named another user as its invitee.
    case notForMe = 3
}

/// Writes `notify_ring_ignored`.
enum IgnoredRingWrite: StoreStatement {
    /// Inserts a row unless the invite has one.
    case once

    /// Invite, room, reason.
    typealias Bindings = Parameters<EventNid, RoomNid, IgnoredRingReason>

    /// The SQL.
    var sql: StaticString { "INSERT OR IGNORE INTO notify_ring_ignored (invite_nid, room_nid, reason) VALUES (?1, ?2, ?3)" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Per suppressed ring.
    var heat: StatementHeat { .hot }
}

/// Reads one invite's row.
enum IgnoredRingQuery: StoreQuery {
    /// By invite.
    case ofInvite

    /// The invite.
    typealias Bindings = EventNid
    /// The reason's code.
    typealias Row = Int64

    /// The SQL; by primary key.
    var sql: StaticString { "SELECT reason FROM notify_ring_ignored WHERE invite_nid = ?1" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
    /// Per call-invite timeline row.
    var heat: StatementHeat { .hot }
}
