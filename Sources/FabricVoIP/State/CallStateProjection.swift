package import FabricCore
package import FabricE2EE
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
package struct CallStateProjection: Projection {
    /// `CallState`.
    package static let name = ProjectionName("CallState")
    /// Per room.
    package static let stage = ProjectionStage.perRoom
    /// The inputs of backbone 2.3's table.
    package static let inputs: Set<InputKind> = [.timeline, .decryption, .redactions, .membership, .roomState]
    package static let output = InputKind.callState

    private let formula: CallRowFormula

    /// The projection for `ownUser`'s account, reading encrypted call events through `plaintext`.
    package init(ownUser: UserId, plaintext: any EventPlaintextSource) {
        formula = CallRowFormula(ownUser: ownUser, events: StoredCallEvents(plaintext: plaintext))
    }

    /// Rewrites the dirty events' index rows and recomputes the calls they and the dirty rooms touch.
    package func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        var affected: Set<CallSlot> = []
        for event in Self.dirtyEvents(in: dirty) {
            guard case .interned(let reference) = try txn.lookup(event) else {
                continue
            }
            let stored = try txn.query(CallSQL.eventByID, reference.nid).first
            let computed = try formula.events.signal(of: reference.nid, in: txn)?.indexRow
            switch (stored, computed) {
            case (.some(let old), .some(let new)) where old == new:
                break
            case (_, .some(let new)):
                try txn.execute(CallSQL.upsertEvent, new, effect: .bookkeeping)
            case (.some, .none):
                try txn.execute(CallSQL.deleteEvent, reference.nid, effect: .bookkeeping)
            case (.none, .none):
                break
            }
            affected.formUnion([stored?.slot, computed?.slot].compactMap(\.self))
        }
        for room in Self.dirtyRooms(in: dirty) {
            guard case .interned(let nid) = try txn.lookup(room) else {
                continue
            }
            affected.formUnion(try txn.query(CallSQL.openByRoom, nid).map(\.slot))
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
        let state = try roomState(of: room, stored: try txn.query(CallSQL.byRoom, room), in: txn)
        let roomMark = StatementEffect.changes([.callState: [.room(roomId)]])
        try txn.execute(CallRoomDelete.events, room, effect: .bookkeeping)
        try txn.execute(CallRoomDelete.calls, room, effect: roomMark)
        for row in state.index {
            try txn.execute(CallSQL.upsertEvent, row, effect: .bookkeeping)
        }
        for row in state.calls {
            try txn.execute(CallSQL.upsert, row, effect: try marks(room: roomId, invites: [row.invite], in: txn))
        }
    }

    package func matchesRebuild(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .inside(let id) = scope.room, case .interned(let room) = try snapshot.lookup(id) else { return true }
        let calls = try snapshot.query(CallSQL.byRoom, room)
        let expected = try roomState(of: room, stored: calls, in: snapshot)
        let index = try snapshot.query(CallSQL.roomEvents, room)
        return expected.calls == calls.sorted { $0.slot < $1.slot }
            && expected.index.sorted { $0.event < $1.event } == index.sorted { $0.event < $1.event }
    }

    /// Recomputes one call and writes its row when it changed.
    private func recompute(_ slot: CallSlot, in txn: inout WriteTransaction) throws(StoreFailure) {
        let key = Parameters(slot.room, slot.call.rawValue)
        let index = try txn.query(CallSQL.callEvents, key)
        let stored = try txn.query(CallSQL.byKey, key).first
        let computed = try formula.row(
            for: slot, index: index, ages: AgeEvidence(stored: stored.map { [$0] } ?? [], origin: txn.origin), in: txn)
        guard computed != stored, case .interned(let roomId) = try txn.identifier(of: slot.room) else {
            return
        }
        let effect = try marks(room: roomId, invites: [stored?.invite, computed?.invite].compactMap(\.self), in: txn)
        if let computed {
            try txn.execute(CallSQL.upsert, computed, effect: effect)
        } else {
            try txn.execute(CallSQL.delete, key, effect: effect)
        }
    }

    /// Every index row and call row of `room` computed from primary data.
    private func roomState<Store: ReadableTransaction & ~Copyable>(
        of room: RoomNid, stored: [CallRow], in store: borrowing Store
    ) throws(StoreFailure) -> RoomCallState {
        var index: [CallEventRow] = []
        for event in try store.query(CallSQL.roomCandidates, room) {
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
}
