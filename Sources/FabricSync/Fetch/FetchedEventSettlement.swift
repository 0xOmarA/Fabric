package import FabricAPI
package import FabricE2EE
package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore

/// The writes every response fetched outside the stream makes besides its merge, in the transaction that
/// stores its events (DC 7.3 steps 5 and 6, 8.7, 8.9, D7).
///
/// - Receipts and the fully-read marker that named an event the merge placed in main take effect at once
///   (`ReceiptResolution`), so events read on another device are known to be read when they are placed
///   (attack R3-INTEGRITY-03).
/// - The relating events bundled in a fetched event (the latest edit, a thread's latest reply) are stored like
///   any other fetched event, unplaced (8.9).
/// - The member events a lazy-loading response returns are display knowledge: they go to
///   `member_profile_seen`, never to the room's current state (D7).
/// - Redactions are settled over every event the response stored, so no unredacted copy of an event Fabric has
///   seen redacted is ever committed (8.7, `RedactionCascade`).
/// - The response's encrypted events are decrypted last, with the stored inbound sessions, as a sync batch's are
///   (`FetchedEventDecryption`; DC 16: a re-paginated evicted page re-decrypts locally). A redacted event never
///   enters the decryptor.
///
/// ```swift
/// let outcome = try TimelineMerge.apply(batch, at: .gap(gap, .backward), evidence: evidence, in: &txn)
/// try settlement.afterMerge(outcome, of: sorted, members: page.state ?? [], in: &txn)
/// ```
package struct FetchedEventSettlement: Sendable {
    /// The account whose own receipts these are.
    package let account: UserId
    /// The redaction cascade, with EI's payload eraser.
    private let cascade: RedactionCascade
    /// EI's decryption of fetched events.
    private let decryption: any FetchedEventDecryption

    /// A settlement for `account` erasing redacted payloads through `payloads` and decrypting fetched events with it.
    package init(account: UserId, eraser payloads: some RedactedPayloadEraser & FetchedEventDecryption) {
        self.account = account
        cascade = RedactionCascade(eraser: payloads)
        decryption = payloads
    }

    /// Settles a merged response: receipts of the placed events, bundled events, member profiles, redactions.
    package func afterMerge(
        _ outcome: MergeOutcome, of sorted: ReceivedRoomEvents, members: [ReceivedEvent], in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try ReceiptResolution.resolve(after: outcome, room: sorted.room, account: account, in: &txn)
        try settle(sorted, members: members, in: &txn)
        try decrypt(sorted, in: &txn)
    }

    /// Stores events no order places yet (fetched by ID, thread replies of a `/relations` page), then settles
    /// them like a merged response.
    package func storeUnplaced(_ sorted: ReceivedRoomEvents, members: [ReceivedEvent], in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try store(sorted.events, room: sorted.room, arrival: sorted.arrival, in: &txn)
        try settle(sorted, members: members, in: &txn)
        try decrypt(sorted, in: &txn)
    }

    /// Decrypts the response's encrypted events of its room that are not redacted.
    private func decrypt(_ sorted: ReceivedRoomEvents, in txn: inout WriteTransaction) throws(StoreFailure) {
        var refs: [EncryptedEventRef] = []
        for ref in try SyncEncryptedEvents.refs(sorted.envelopes, room: sorted.room, in: txn)
        where try txn.query(FetchedRedactionProbe.byNid, ref.nid).first != RedactionState.redacted.rawValue {
            refs.append(ref)
        }
        guard !refs.isEmpty else {
            return
        }
        try decryption.decryptFetched(refs, room: sorted.room, in: &txn)
    }

    /// Bundles, member profiles and redactions of a response whose events are stored.
    private func settle(_ sorted: ReceivedRoomEvents, members: [ReceivedEvent], in txn: inout WriteTransaction) throws(StoreFailure) {
        try OutgoingReconciliation.settle(sorted.envelopes, room: sorted.room, account: account, in: &txn)
        let bundled = sorted.envelopes.flatMap { BundledRelatingEvents.of($0).events }
        let relating = ReceivedRoomEvents(
            bundled.map(ReceivedEvent.init(event:)), room: sorted.room, wireOrder: .oldestFirst, arrival: sorted.arrival)
        try store(relating.events, room: sorted.room, arrival: sorted.arrival, in: &txn)
        let profiles = try MemberProfiles.record(members, room: sorted.room, arrival: sorted.arrival, in: &txn)
        let roomNid = try txn.intern(sorted.room)
        let rules = try StateValidationRules.stored(room: roomNid, in: txn).rules
        _ = try cascade.settle(stored: sorted.ids + relating.ids + profiles, room: sorted.room, rules: rules, in: &txn)
    }

    /// Stores `events` of `room` unplaced; an event first received in another room is that room's and is left
    /// alone.
    private func store(_ events: [BatchEvent], room: RoomId, arrival: Arrival, in txn: inout WriteTransaction) throws(StoreFailure) {
        let slots = TimelineSlots(room: room, roomNid: try txn.intern(room))
        for event in events {
            let reference = try txn.intern(event.id, receivedIn: slots.roomNid)
            guard reference.container == slots.roomNid else {
                continue
            }
            try slots.store(event, as: reference.nid, arrival: arrival, &txn)
        }
    }
}

/// `member_profile_seen`: the member events pagination, `/context` and by-ID fetches return (D7).
enum MemberProfiles {
    /// Records each valid member event of `room` among `members` as display knowledge, storing its envelope
    /// unplaced; returns the IDs of the stored member events.
    static func record(_ members: [ReceivedEvent], room: RoomId, arrival: Arrival, in txn: inout WriteTransaction)
        throws(StoreFailure) -> [EventId]
    {
        let roomNid = try txn.intern(room)
        let slots = TimelineSlots(room: room, roomNid: roomNid)
        var stored: [EventId] = []
        for member in members {
            guard case .valid(let event, let raw) = member.event, event.room == room, event.type.rawValue == StateTypes.member,
                case .state(let key) = event.category, let user = try? UserId(key.rawValue)
            else {
                continue
            }
            let reference = try txn.intern(event.eventId, receivedIn: roomNid)
            guard reference.container == roomNid else {
                continue
            }
            try slots.store(BatchEvent(event, raw: raw.bytes), as: reference.nid, arrival: arrival, &txn)
            try txn.execute(
                MemberProfileUpsert.seen, Parameters(roomNid, try txn.intern(user), event.content.raw.bytes, reference.nid),
                effect: .changes([.membership: [.room(room), .user(user)]]))
            stored.append(event.eventId)
        }
        return stored
    }
}

/// Writes one member's display knowledge.
private enum MemberProfileUpsert: StoreStatement {
    /// The upsert.
    case seen

    /// Room, user, content bytes, the member event.
    typealias Bindings = Parameters<RoomNid, UserNid, [UInt8], EventNid>

    /// The SQL; the newest response wins.
    var sql: StaticString {
        """
        INSERT INTO member_profile_seen (room_nid, user_nid, content, event_nid, seen_commit)
        VALUES (?1, ?2, ?3, ?4, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (room_nid, user_nid) DO UPDATE SET
          content = excluded.content, event_nid = excluded.event_nid, seen_commit = excluded.seen_commit
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per member of a page.
    var heat: StatementHeat { .hot }
}

/// EI's decryption of events fetched outside the stream (EI 1.20 `DecryptionService.decryptFetched`), declared here so
/// the settlement can call it whatever stands in for EI.
package protocol FetchedEventDecryption: Sendable {
    /// Decrypts `events` of `room` inside the fetch's transaction.
    func decryptFetched(_ events: [EncryptedEventRef], room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure)
}

/// Reads an event's redaction state.
enum FetchedRedactionProbe: StoreQuery {
    /// By integer.
    case byNid

    /// The event.
    typealias Bindings = EventNid
    /// The `RedactionState` code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT redaction FROM event WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
