package import FabricAPI
package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore

/// Public rooms the account reads without joining (owner 2026-11-22, question 5): a room of the server's directory whose
/// history anyone may read is stored with the own membership `outsider`, its current state from one snapshot, and its
/// timeline as one gap at its newest point, which the pagination controller then fills page by page, decrypting nothing
/// (only unencrypted rooms are opened) and indexing each page for search in the page's own transaction, as for any room.
///
/// Nothing is sent to anyone: the reads are GETs, the room is in no list, never notifies (the ledger counts joined rooms
/// only), and the send gate refuses every send there as `notJoined`. A join moves it to `joined` through the membership
/// machine like any other room.
///
/// ```swift
/// let opened = try OutsiderRooms.open(room, newest: token, state: state, issuedAt: commit, account: me, in: &txn)
/// try OutsiderRooms.refresh(room, newest: laterToken, in: &txn)   // later: a gap above what is stored
/// ```
package enum OutsiderRooms {
    /// What `open` did.
    package enum Opening: Sendable, Equatable {
        /// The room was stored as read without joining.
        case opened
        /// The store already knew the room with this own membership; nothing was written.
        case alreadyKnown(OwnMembership)
        /// Its state names an encryption algorithm: nothing anyone outside can read, so nothing was written.
        case encrypted
    }

    /// Stores `room` as read without joining, in the caller's transaction: its `room_meta` row (`outsider`, a sealed live
    /// end), its current `state` as a complete snapshot read at `issuedAt`, and one gap at the top of its main timeline
    /// whose backward token is `newest` (the `start` of a `/messages` read backwards from the live end). A room the store
    /// already knows, or whose state says it is encrypted, is left as it is.
    package static func open(
        _ room: RoomId, newest: PaginationToken, state: [ReceivedEvent], issuedAt: CommitSeq, account: UserId, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> Opening {
        let nid = try txn.intern(room)
        if case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn) {
            return .alreadyKnown(meta.ownMembership)
        }
        let events = state.compactMap { received -> Decoded<TimelineEvent>? in
            guard let document = try? JSONDocument.parse(received.event.raw.bytes) else {
                return nil
            }
            return TimelineEvent.decode(document.root, room: .container(room))
        }
        guard !state.contains(where: Self.isEncryption) else {
            return .encrypted
        }
        let commit = try PendingCommit.read(in: txn)
        try RoomMetaStore.insertOutsider(room: room, nid: nid, commit: commit, in: &txn)
        let ingest = RoomStateIngest(account: account)
        let chunk = try ingest.applySnapshotChunk(events, room: room, issuedAt: issuedAt, position: .first, in: &txn)
        _ = try ingest.finishSnapshot(room: room, firstChunkCommit: chunk.commit, issuedAt: issuedAt, in: &txn)
        try placeTopGap(room, nid: nid, newest: newest, in: &txn)
        return .opened
    }

    /// Puts a gap with backward token `newest` above everything stored of `room`, which an outsider room's next page reads
    /// down from until it reaches the stored events (the merge then deletes the gap the page proved empty). A top that is
    /// already a gap takes the newer token. Nothing happens for a room that is not stored as read without joining.
    package static func refresh(_ room: RoomId, newest: PaginationToken, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let nid) = try txn.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn),
            meta.ownMembership == .outsider
        else {
            return
        }
        try placeTopGap(room, nid: nid, newest: newest, in: &txn)
    }

    /// The rooms stored as read without joining, in room ID order.
    package static func stored(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomId] {
        var rooms: [RoomId] = []
        for nid in try snapshot.query(OutsiderRoomsQuery.all, NoBindings()) {
            if case .interned(let room) = try snapshot.identifier(of: nid) {
                rooms.append(room)
            }
        }
        return rooms.sorted { $0.rawValue < $1.rawValue }
    }

    /// The gap at the top of `room`'s main sequence, created with the sequence when the room has none.
    private static func placeTopGap(_ room: RoomId, nid: RoomNid, newest: PaginationToken, in txn: inout WriteTransaction) throws(StoreFailure) {
        let slots = TimelineSlots(room: room, roomNid: nid)
        let main: SequenceID
        if let existing = try slots.mainSequence(txn) {
            main = existing
        } else {
            main = try slots.createSequence(.main, membershipEpoch: try slots.meta(txn).membershipEpoch, &txn)
        }
        let last = try slots.last(of: main, txn)
        if let gap = last?.gap {
            let record = try slots.gap(gap, txn)
            try slots.update(record.rewritten(tokens: GapTokens(backward: newest, forward: record.tokens.forward), cause: record.cause), &txn)
            return
        }
        let gap = try slots.insertGap(in: main, tokens: GapTokens(backward: newest, forward: nil), cause: .roomTop, &txn)
        let lower: KeyBound = last.map { .key($0.order) } ?? .open
        guard let key = try MergeRun.keys(lower, .open, count: 1, packing: .againstLower).first else {
            throw TimelineSlots.invariant("order key allocation returned no key")
        }
        try slots.insert(SlotItem(sequence: main, order: key, content: .gap(gap)), event: nil, &txn)
    }

    /// Whether `received` is the room's `m.room.encryption` state event.
    private static func isEncryption(_ received: ReceivedEvent) -> Bool {
        guard case .object(let event) = received.jsonValue(), case .string(let type)? = event["type"] else {
            return false
        }
        return type == "m.room.encryption"
    }
}

/// The rooms whose own membership is `outsider`.
enum OutsiderRoomsQuery: StoreQuery {
    /// Every one.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// A room.
    typealias Row = RoomNid

    /// The SQL: `room_meta` holds one row per room the store knows.
    var sql: StaticString { "SELECT room_nid FROM room_meta WHERE own_membership = 6 ORDER BY room_nid" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
