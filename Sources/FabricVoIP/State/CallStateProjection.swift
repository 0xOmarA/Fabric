package import FabricCore
package import FabricStore

/// The call-state projection (ES 1.6.3, backbone 2.3: stage `perRoom`, output `callState`), registered in both
/// roles so PN's ring decider in the same transaction sees every call the batch settles (V2, V3, C106).
///
/// It runs on `timeline`, `decryption` and `redactions` marks at event scopes (an event stored, decrypted or
/// redacted) and on `membership` and `roomState` marks at room scopes (the other party leaving settles open
/// calls). For each dirty event it rewrites the event's `call_event` row and recomputes the calls the old and
/// new row belong to; for each dirty room it recomputes the room's invited and answered calls. A recomputation
/// reads one call's own rows, so `apply` is bounded by the delta, never by the room. Every changed or removed
/// record marks `callState` at its room and at its invite event, the scopes `CallStateReader.changes(in:)`
/// reads.
///
/// ```swift
/// let registry = try ProjectionRegistry([CallStateProjection(ownUser: account, plaintext: payloads), ...])
/// ```
package struct CallStateProjection: Projection {
    /// `CallState`.
    package static let name = ProjectionName("CallState")
    /// Per room.
    package static let stage = ProjectionStage.perRoom
    /// The inputs of backbone 2.3's table.
    package static let inputs: Set<InputKind> = [.timeline, .decryption, .redactions, .membership, .roomState]
    /// Call state.
    package static let output = InputKind.callState

    /// The row formula.
    private let formula: CallRowFormula

    /// The projection for `ownUser`'s account, reading encrypted call events through `plaintext`.
    package init(ownUser: UserId, plaintext: any CallPlaintextSource) {
        formula = CallRowFormula(ownUser: ownUser, events: StoredCallEvents(plaintext: plaintext))
    }

    /// Rewrites the dirty events' index rows and recomputes the calls they and the dirty rooms touch.
    package func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        var affected: Set<CallSlot> = []
        for event in Self.dirtyEvents(in: dirty) {
            guard case .interned(let reference) = try txn.lookup(event) else {
                continue
            }
            let stored = try txn.query(CallEventByEvent.row, reference.nid).first
            let computed = try formula.events.signal(of: reference.nid, in: txn)?.indexRow
            switch (stored, computed) {
            case (.some(let old), .some(let new)) where old == new:
                break
            case (_, .some(let new)):
                try txn.execute(CallEventUpsert.row, new, effect: .bookkeeping)
            case (.some, .none):
                try txn.execute(CallEventDelete.row, reference.nid, effect: .bookkeeping)
            case (.none, .none):
                break
            }
            affected.formUnion([stored?.slot, computed?.slot].compactMap(\.self))
        }
        for room in Self.dirtyRooms(in: dirty) {
            guard case .interned(let nid) = try txn.lookup(room) else {
                continue
            }
            affected.formUnion(try txn.query(CallsOpenInRoom.rows, nid).map(\.slot))
        }
        for slot in affected.sorted() {
            try recompute(slot, in: &txn)
        }
    }

    /// Recomputes every call of the scope's room from primary data, keeping recorded ages.
    package func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .inside(let roomId) = scope.room, case .interned(let room) = try txn.lookup(roomId) else {
            return
        }
        let state = try roomState(of: room, stored: try txn.query(CallsOfRoom.rows, room), in: txn)
        let roomMark = StatementEffect.changes([.callState: [.room(roomId)]])
        try txn.execute(CallRoomDelete.events, room, effect: .bookkeeping)
        try txn.execute(CallRoomDelete.calls, room, effect: roomMark)
        for row in state.index {
            try txn.execute(CallEventUpsert.row, row, effect: .bookkeeping)
        }
        for row in state.calls {
            try txn.execute(CallUpsert.row, row, effect: try marks(room: roomId, invites: [row.invite], in: txn))
        }
    }

    /// The digest of what `rebuild` would write for the scope's room.
    package func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ProjectionDigest
    {
        guard case .inside(let roomId) = scope.room, case .interned(let room) = try snapshot.lookup(roomId) else {
            return RoomCallState(index: [], calls: []).digest
        }
        return try roomState(of: room, stored: try snapshot.query(CallsOfRoom.rows, room), in: snapshot).digest
    }

    /// The digest of the scope's room's stored rows.
    package func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ProjectionDigest
    {
        guard case .inside(let roomId) = scope.room, case .interned(let room) = try snapshot.lookup(roomId) else {
            return RoomCallState(index: [], calls: []).digest
        }
        return RoomCallState(
            index: try snapshot.query(CallEventsOfRoom.rows, room), calls: try snapshot.query(CallsOfRoom.rows, room)
        ).digest
    }

    /// Recomputes one call and writes its row when it changed.
    private func recompute(_ slot: CallSlot, in txn: inout WriteTransaction) throws(StoreFailure) {
        let key = Parameters(slot.room, slot.call.rawValue)
        let index = try txn.query(CallEventsOfCall.rows, key)
        let stored = try txn.query(CallByKey.row, key).first
        let computed = try formula.row(
            for: slot, index: index, ages: AgeEvidence(stored: stored.map { [$0] } ?? [], origin: txn.origin), in: txn)
        guard computed != stored, case .interned(let roomId) = try txn.identifier(of: slot.room) else {
            return
        }
        let effect = try marks(room: roomId, invites: [stored?.invite, computed?.invite].compactMap(\.self), in: txn)
        if let computed {
            try txn.execute(CallUpsert.row, computed, effect: effect)
        } else {
            try txn.execute(CallDelete.row, key, effect: effect)
        }
    }

    /// Every index row and call row of `room` computed from primary data.
    private func roomState<Store: CallStoreReading & ~Copyable>(
        of room: RoomNid, stored: [CallRow], in store: borrowing Store
    ) throws(StoreFailure) -> RoomCallState {
        var index: [CallEventRow] = []
        for event in try store.query(RoomCallEventScan.candidates, room) {
            if let row = try formula.events.signal(of: event, in: store)?.indexRow, row.room == room {
                index.append(row)
            }
        }
        let byCall = Dictionary(grouping: index, by: \.slot)
        let ages = AgeEvidence(stored: stored, origin: nil)
        var calls: [CallRow] = []
        for slot in byCall.keys.sorted() {
            let ordered = (byCall[slot] ?? []).sorted { $0.precedes($1) }
            if let row = try formula.row(for: slot, index: ordered, ages: ages, in: store) {
                calls.append(row)
            }
        }
        return RoomCallState(index: index, calls: calls)
    }

    /// The `callState` marks of a changed call: its room and its invite events.
    private func marks(room: RoomId, invites: [EventNid], in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> StatementEffect
    {
        var scopes: Set<DirtyScope> = [.room(room)]
        for invite in invites {
            if case .interned(let event) = try txn.identifier(of: invite) {
                scopes.insert(.event(room, event))
            }
        }
        return .changes([.callState: scopes])
    }

    /// The events named by event scopes of `timeline`, `decryption` and `redactions`, in ID order.
    private static func dirtyEvents(in dirty: DirtySet) -> [EventId] {
        let events = [InputKind.timeline, .decryption, .redactions].flatMap { dirty.scopes(of: $0) }.compactMap {
            scope -> EventId? in
            switch scope {
            case .event(_, let event): event
            case .account, .room, .thread, .user: nil
            }
        }
        return Set(events).sorted()
    }

    /// The rooms named by `membership` and `roomState` scopes, in ID order.
    private static func dirtyRooms(in dirty: DirtySet) -> [RoomId] {
        let rooms = [InputKind.membership, .roomState].flatMap { dirty.scopes(of: $0) }.compactMap { scope -> RoomId? in
            switch scope.room {
            case .inside(let room): room
            case .outsideRooms: nil
            }
        }
        return Set(rooms).sorted()
    }
}

/// Every call row of one room and the index rows they were reduced from.
private struct RoomCallState {
    /// Index rows in event order.
    let index: [CallEventRow]
    /// Call rows in call order.
    let calls: [CallRow]

    /// The digest of the rows, each optional column prefixed with its presence.
    var digest: ProjectionDigest {
        var digester = ProjectionDigester()
        for row in index.sorted(by: { $0.event < $1.event }) {
            digester.add(row.event.value)
            digester.add(row.call.rawValue)
            digester.add(row.fact.kind.rawValue)
            Self.add(row.fact.detail, to: &digester)
            digester.add(row.sender.value)
            Self.add(row.party?.rawValue, to: &digester)
            digester.add(row.originTimestamp)
        }
        digester.add(-1)
        for row in calls.sorted(by: { $0.slot < $1.slot }) {
            digester.add(row.slot.call.rawValue)
            digester.add(row.direction.rawValue)
            digester.add(row.caller.value)
            Self.add(row.callerParty?.rawValue, to: &digester)
            digester.add(row.invite.value)
            digester.add(row.invitee.rawValue)
            digester.add(row.media.rawValue)
            digester.add(row.lifetimeMilliseconds)
            digester.add(row.originTimestamp)
            digester.add(row.ageMilliseconds == nil ? 0 : 1)
            digester.add(row.ageMilliseconds ?? 0)
            digester.add(row.levelCode.rawValue)
            digester.add(row.phase.code.rawValue)
            Self.add(row.phase.hangupReason, to: &digester)
            digester.add(row.answerOrigin.rawValue)
            Self.add(row.answerParty, to: &digester)
        }
        return digester.finish()
    }

    /// Adds an optional text with a presence tag, so absent and empty differ.
    private static func add(_ text: String?, to digester: inout ProjectionDigester) {
        digester.add(text == nil ? 0 : 1)
        digester.add(text ?? "")
    }
}
