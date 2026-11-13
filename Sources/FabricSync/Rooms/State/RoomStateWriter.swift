package import FabricCore
internal import FabricJSON
package import FabricProtocol
package import FabricStore
internal import Foundation

/// `writeKey` of DC 6.6: the one path by which a state event enters a room's current state.
///
/// It records the event in `event` (first arrival kept), validates the content under the room's version rules
/// (invalid content still takes the key and reads as absent, C47), upserts `room_state`, keeps `room_member`
/// as the decoded index of the member keys, and feeds `m.room.encryption` to the sticky encryption state.
/// Snapshots fetched outside the stream are applied with `SnapshotProtection.streamWins`, so a key the stream
/// wrote after the snapshot's request keeps the stream's value (DC 6.5). Deletion happens only in
/// `deleteAbsent`, which only complete snapshots call (C49).
///
/// ```swift
/// let outcome = try RoomStateWriter.write(item, as: .streamDelta, context: context, in: &txn)
/// ```
package enum RoomStateWriter {
    /// Writes one state key.
    package static func write(_ item: StateItem, as source: StateSource, context: StateWriteContext, in txn: inout WriteTransaction)
        throws(StoreFailure) -> KeyWriteOutcome
    {
        if case .streamWins(let issuedAt) = context.protection,
            let existing = try txn.query(StateRowQuery.byKey, Parameters(context.nid, item.type.rawValue, item.stateKey.rawValue)).first,
            case .streamDelta = existing.source, existing.writtenCommit > issuedAt
        {
            try recordInviteTokens(item, context: context, in: &txn)
            return .kept
        }
        let reference = try txn.intern(item.eventId, receivedIn: context.nid)
        guard reference.container == context.nid else {
            return .skipped(.eventOfAnotherRoom)
        }
        try recordInviteTokens(item, context: context, in: &txn)
        try record(item, event: reference.nid, context: context, in: &txn)
        let reading = MemberReading(item)
        let validity = validity(of: item, member: reading, rules: context.rules)
        try txn.execute(
            StateUpsert.upsert,
            Parameters(context.nid, item.type.rawValue, item.stateKey.rawValue, reference.nid, validity, source, context.commit),
            effect: .changes([.roomState: [.room(context.room)]]))
        let member = try index(reading, validity: validity, context: context, in: &txn)
        let encryption = try observeEncryption(item, event: reference.nid, validity: validity, context: context, in: &txn)
        return .written(KeyWrite(validity: validity, member: member, encryption: encryption))
    }

    /// Deletes the non-member keys of `selection` that a complete snapshot did not write: keys written before
    /// `firstCommit` (the snapshot's first chunk or part), except, under `streamWins`, keys the stream wrote
    /// after the snapshot's request (DC 6.5, 6.6).
    ///
    /// The room's `m.room.create` is never deleted: it never changes, so a snapshot without it is the server's omission.
    /// Synapse 1.165 leaves it out of the timeline and `state_after` of every room version 12 room when the filter
    /// names rooms, as Fabric's per-room snapshot does.
    package static func deleteAbsent(
        of selection: StateTypeFilter, firstCommit: CommitSeq, context: StateWriteContext, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let effect = StatementEffect.changes([.roomState: [.room(context.room)]])
        switch (selection, context.protection) {
        case (.all, .none):
            try txn.execute(AbsentStateDelete.everyType, Parameters(context.nid, firstCommit), effect: effect)
        case (.all, .streamWins(let issuedAt)):
            try txn.execute(ProtectedAbsentStateDelete.everyType, Parameters(context.nid, firstCommit, issuedAt), effect: effect)
        case (.listed(let types), .none):
            for type in types where type.rawValue != StateTypes.member && type.rawValue != StateTypes.create {
                try txn.execute(AbsentTypedStateDelete.listedType, Parameters(context.nid, firstCommit, type.rawValue), effect: effect)
            }
        case (.listed(let types), .streamWins(let issuedAt)):
            for type in types where type.rawValue != StateTypes.member && type.rawValue != StateTypes.create {
                try txn.execute(
                    ProtectedAbsentTypedStateDelete.listedType, Parameters(context.nid, firstCommit, type.rawValue, issuedAt),
                    effect: effect)
            }
        }
    }

    /// Validates the stored key of `type` (state key `""`) again under `rules`, after the room's create event
    /// named its version; returns the new validity when the row exists. Stored bytes that no longer parse are
    /// `corruptRow`.
    @discardableResult
    package static func revalidate(_ type: String, rules: StateValidationRules, context: StateWriteContext, in txn: inout WriteTransaction)
        throws(StoreFailure) -> FabricStore.StateContentValidity?
    {
        guard let row = try txn.query(StateContentQuery.byKey, Parameters(context.nid, type, "")).first,
            let eventType = try? EventType(type)
        else {
            return nil
        }
        let content = try row.storedContent().map(StateItemContent.decoded) ?? .unreadable
        let validity = contentValidity(type: eventType, content: content, rules: rules)
        guard validity != row.validity else {
            return validity
        }
        try txn.execute(
            StateValidityUpdate.byKey, Parameters(validity, context.nid, type, ""), effect: .changes([.roomState: [.room(context.room)]]))
        return validity
    }

    /// Records the accepted third-party invitation tokens a member item names (DC 9.9), whether or not it takes its key:
    /// a member event kept out by the stream-wins rule was still seen.
    private static func recordInviteTokens(_ item: StateItem, context: StateWriteContext, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard item.isMember else {
            return
        }
        try AcceptedInviteTokens.record(memberEvent: item.raw.bytes, room: context.nid, roomId: context.room, in: &txn)
    }

    /// Records the event in `event`, keeping an earlier arrival.
    static func record(_ item: StateItem, event: EventNid, context: StateWriteContext, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let sender = try txn.intern(item.sender)
        try txn.execute(
            StateEventInsert.insertIfAbsent,
            Parameters(
                event, context.nid, sender, item.type.rawValue, item.stateKey.rawValue, item.originServerTimestamp.milliseconds,
                item.decodeOutcome, item.raw.bytes, Int64(item.raw.bytes.count), context.arrival.code, context.commit),
            effect: .changes([.roomState: [.room(context.room)]]))
    }

    /// The stored validity of an item: invalid when its content breaks its type's rule, when the envelope was
    /// unreadable, or when a member key is not a user ID.
    private static func validity(of item: StateItem, member: MemberReading, rules: StateValidationRules) -> FabricStore.StateContentValidity {
        if case .invalidKey = member {
            return .invalidTreatedAbsent
        }
        return contentValidity(type: item.type, content: item.content, rules: rules)
    }

    /// The validity of a content under `rules`.
    private static func contentValidity(type: EventType, content: StateItemContent, rules: StateValidationRules) -> FabricStore.StateContentValidity {
        guard case .decoded(let view) = content else {
            return .invalidTreatedAbsent
        }
        switch rules.rules.validateStateContent(type: type, content: view) {
        case .valid, .notChecked: return .valid
        case .invalid: return .invalidTreatedAbsent
        }
    }

    /// Keeps `room_member` equal to the decoded member keys: a valid member event upserts its row, an invalid
    /// one removes it (the key reads as absent). `room_member_count` moves with every row that starts or stops
    /// being joined or invited, so the count is never recounted (DC 10.2, Law 11).
    private static func index(_ reading: MemberReading, validity: FabricStore.StateContentValidity, context: StateWriteContext, in txn: inout WriteTransaction)
        throws(StoreFailure) -> MemberChange?
    {
        guard case .member(let user, let content) = reading else {
            return nil
        }
        let userNid = try txn.intern(user)
        let before = try txn.query(MemberRowQuery.byUser, Parameters(context.nid, userNid)).first.map { MemberIndexState.present($0.membership) }
            ?? .absent
        let effect = StatementEffect.changes([.membership: [.room(context.room)], .roomState: [.room(context.room)]])
        let after: MemberIndexState
        if case .valid = validity, let content {
            let name = content.displayName
            try txn.execute(
                MemberUpsert.upsert,
                Parameters(
                    context.nid, userNid, user.rawValue, Membership(content.membership), name, content.avatarUrl?.rawValue,
                    name.map { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }),
                effect: effect)
            after = .present(Membership(content.membership))
        } else {
            try txn.execute(MemberDelete.byUser, Parameters(context.nid, userNid), effect: effect)
            after = .absent
        }
        switch (before.isJoinedOrInvited, after.isJoinedOrInvited) {
        case (false, true): try txn.execute(MemberCountMove.increment, context.nid, effect: effect)
        case (true, false): try txn.execute(MemberCountMove.decrement, context.nid, effect: effect)
        case (true, true), (false, false): break
        }
        return before == after ? nil : MemberChange(user: user, before: before, after: after)
    }

    /// Feeds the room's `m.room.encryption` (state key `""`) to the sticky encryption state.
    private static func observeEncryption(
        _ item: StateItem, event: EventNid, validity: FabricStore.StateContentValidity, context: StateWriteContext, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> EncryptionChange? {
        guard item.type.rawValue == StateTypes.encryption, item.stateKey.rawValue.isEmpty else {
            return nil
        }
        let observation: EncryptionObservation
        if case .valid = validity, case .decoded(let view) = item.content, let content = try? RoomEncryptionContent(json: view) {
            observation = .validEvent(EncryptionSettings(content: content, event: event))
        } else {
            observation = .invalidOrRedacted
        }
        return try RoomEncryptionStore.observe(observation, evidence: context.evidence, room: context.room, nid: context.nid, in: &txn)
    }
}
