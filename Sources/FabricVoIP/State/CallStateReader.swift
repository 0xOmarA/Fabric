package import FabricCore
package import FabricStore

/// The committed call facts PN's ring decider and the call UI read (ES 1.6.3, PN 1.9, PN 5.3), inside the
/// writer's transaction or over a snapshot.
///
/// `changes(in:)` reports exactly the records the call-state projection changed in this transaction (the
/// `callState` marks at invite events), so the ledger, one stage later, decides rings over the whole batch
/// after decryption. `activeCall(at:in:)` answers whether the account has a call in progress, ignoring answered
/// calls older than 4 hours of server age without a hangup, so a peer that vanished mid-call cannot silence
/// future rings forever.
///
/// ```swift
/// let reader = CallStateReader(ownUser: account)
/// for change in try reader.changes(in: txn) { ... }
/// let busy = try reader.activeCall(at: homeserverNow, in: txn)
/// ```
package struct CallStateReader: Sendable {
    /// How long an answered call without a hangup counts as in progress.
    package static let activeCallHorizon = Duration.seconds(4 * 60 * 60)

    /// The account's user.
    private let ownUser: UserId

    /// A reader for `ownUser`'s account.
    package init(ownUser: UserId) {
        self.ownUser = ownUser
    }

    /// The records this transaction changed, in invite order: updated records and invites whose record is gone.
    package func changes(in txn: borrowing WriteTransaction) throws(StoreFailure) -> [CallRecordChange] {
        let invites = txn.dirty.scopes(of: .callState).compactMap { scope -> CallInviteScope? in
            switch scope {
            case .event(let room, let event): CallInviteScope(room: room, invite: event)
            case .account, .room, .thread, .user: nil
            }
        }
        var changes: [CallRecordChange] = []
        for scope in Set(invites).sorted(by: { $0.invite < $1.invite }) {
            guard case .interned(let reference) = try txn.lookup(scope.invite),
                let row = try txn.query(CallByInvite.row, reference.nid).first
            else {
                changes.append(.removed(room: scope.room, invite: scope.invite))
                continue
            }
            changes.append(.updated(try record(of: row, in: txn)))
        }
        return changes
    }

    /// The record of `call`, `.confirmedAbsent` when the store holds no invite for it.
    package func record<Store: CallStoreReading & ~Copyable>(_ call: CallKey, in store: borrowing Store)
        throws(StoreFailure) -> Knowledge<CallRecord>
    {
        guard case .interned(let room) = try store.lookup(call.room),
            let row = try store.query(CallByKey.row, Parameters(room, call.call.rawValue)).first
        else {
            return .confirmedAbsent
        }
        return .known(try record(of: row, in: store))
    }

    /// Whether the account has an answered call in progress as of `now` on the homeserver's clock.
    package func activeCall<Store: CallStoreReading & ~Copyable>(at now: ServerInstant, in store: borrowing Store)
        throws(StoreFailure) -> ActiveCallState
    {
        let since = now.advanced(by: .zero - Self.activeCallHorizon).milliseconds
        let ours = try store.query(CallsAnsweredSince.rows, since).first { row in
            switch (row.direction, row.answer) {
            case (.outgoing, _), (.incoming, .answered(.ownUser, _)): true
            case (.incoming, .none), (.incoming, .answered(.otherUser, _)): false
            }
        }
        guard let ours, case .interned(let room) = try store.identifier(of: ours.slot.room) else {
            return ActiveCallState.none
        }
        return .active(CallKey(room: room, call: ours.slot.call))
    }

    /// The record of a stored row, resolving its integers.
    private func record<Store: CallStoreReading & ~Copyable>(of row: CallRow, in store: borrowing Store)
        throws(StoreFailure) -> CallRecord
    {
        guard case .interned(let room) = try store.identifier(of: row.slot.room),
            case .interned(let caller) = try store.identifier(of: row.caller),
            case .interned(let invite) = try store.identifier(of: row.invite)
        else {
            throw .corruptRow(RowLocation(module: .voip, column: "call", defect: .outOfRange))
        }
        return CallRecord(
            call: CallKey(room: room, call: row.slot.call), invite: invite, direction: row.direction,
            caller: CallParty(user: caller, party: row.callerParty), invitee: row.invitee, media: row.media,
            lifetime: .milliseconds(row.lifetimeMilliseconds),
            originTimestamp: ServerInstant(milliseconds: row.originTimestamp),
            ageAtReceipt: row.ageMilliseconds.map { EventAge.atReceipt(reportedMilliseconds: $0, window: .unobserved) }
                ?? .unknown(.notReportedByServer),
            protocolLevel: row.level, phase: row.phase, answer: row.answer)
    }
}

/// One record change PN reads.
package enum CallRecordChange: Sendable, Equatable {
    /// The record was created or changed.
    case updated(CallRecord)
    /// The invite's record is gone (the invite was redacted or no longer decodes); a ring for it stops.
    case removed(room: RoomId, invite: EventId)
}

/// An invite event named by a `callState` mark.
private struct CallInviteScope: Hashable {
    /// The room.
    let room: RoomId
    /// The invite event.
    let invite: EventId
}
