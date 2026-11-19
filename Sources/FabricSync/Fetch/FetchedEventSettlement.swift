package import FabricAPI
package import FabricCore
package import FabricE2EE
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
/// - Redactions are settled over every event the response stored, so no unredacted copy of an event
///   Fabric has seen redacted is ever committed (8.7, `RedactionCascade`).
/// - Last, every stored encrypted event the response brought (its events and the events bundled in them) that
///   is still unredacted goes to EI's decryption (EI 1.20 "every path"), which records a decrypted payload or
///   an undecryptable row for each. Late keys find waiting events through the undecryptable rows alone, so an
///   encrypted event stored here without either row would stay a placeholder for good, whatever keys arrive.
///
/// ```swift
/// let outcome = try TimelineMerge.apply(batch, at: .gap(gap, .backward), evidence: evidence, in: &txn)
/// try settlement.afterMerge(outcome, of: sorted, members: page.state ?? [], in: &txn)
/// ```
package struct FetchedEventSettlement: Sendable {
    /// The account whose own receipts these are.
    package let account: UserId
    /// EI's decryption and erasure of the stored events' payloads.
    private let payloads: any FetchedEventPayloads
    /// The redaction cascade, erasing through `payloads`.
    private let cascade: RedactionCascade

    /// A settlement for `account` decrypting stored events and erasing redacted payloads through `payloads`.
    package init(account: UserId, payloads: any FetchedEventPayloads) {
        self.account = account
        self.payloads = payloads
        cascade = RedactionCascade(eraser: payloads)
    }

    /// Settles a merged response: receipts of the placed events, bundled events, member profiles, redactions.
    package func afterMerge(
        _ outcome: MergeOutcome, of sorted: ReceivedRoomEvents, members: [ReceivedEvent], in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try ReceiptResolution.resolve(after: outcome, room: sorted.room, account: account, in: &txn)
        try settle(sorted, members: members, in: &txn)
    }

    /// Stores events no order places yet (fetched by ID, thread replies of a `/relations` page), then settles
    /// them like a merged response.
    package func storeUnplaced(_ sorted: ReceivedRoomEvents, members: [ReceivedEvent], in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try store(sorted.events, room: sorted.room, arrival: sorted.arrival, in: &txn)
        try settle(sorted, members: members, in: &txn)
    }

    /// Bundles, member profiles, redactions and decryption of a response whose events are stored.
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
        let encrypted = try EncryptedEventRefs.stored(sorted.ids + relating.ids, room: sorted.room, in: txn)
        if !encrypted.isEmpty {
            try payloads.decryptStored(encrypted, room: sorted.room, in: &txn)
        }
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

/// EI's side of the events a response outside the stream stores (EI 1.20, DC 7.3 step 5, 8.8, 8.9): the
/// decryption of its encrypted events, and the erasure of a redacted event's payload that every redaction
/// cascade needs.
///
/// FabricSync declares it so its tests can run without EI's module; the account runtime, the app's lease
/// pagination and the host wire `DecryptionPayloads` over EI's decryption service.
package protocol FetchedEventPayloads: RedactedPayloadEraser {
    /// Decrypts `events`, stored unredacted in the container `room` by this transaction, recording a decrypted
    /// payload or an undecryptable row for each.
    func decryptStored(_ events: [EncryptedEventRef], room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure)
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

/// Writes one member's display knowledge (a page's member event, a search result's profile).
enum MemberProfileUpsert: StoreStatement {
    /// The upsert.
    case seen

    /// Room, user, content bytes, the member event.
    typealias Bindings = Parameters<RoomNid, UserNid, [UInt8], EventNid>

    /// The SQL; the newest member event wins, by its `origin_server_ts`, never the newest response: a page scrolled
    /// back to carries each sender's member event as it stood then, which must not replace the newer one a later page
    /// carried. A sender's lookup (`event_nid` NULL) asked the server for the member's state now, so no page replaces
    /// it; a later change of theirs comes with the stream and gives them a row in the room's members.
    var sql: StaticString {
        """
        INSERT INTO member_profile_seen (room_nid, user_nid, content, event_nid, seen_commit)
        VALUES (?1, ?2, ?3, ?4, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (room_nid, user_nid) DO UPDATE SET
          content = excluded.content, event_nid = excluded.event_nid, seen_commit = excluded.seen_commit
        WHERE (member_profile_seen.event_nid IS NOT NULL
          AND (SELECT origin_ts FROM event WHERE event_nid = excluded.event_nid)
            >= coalesce((SELECT origin_ts FROM event WHERE event_nid = member_profile_seen.event_nid), 0))
          OR (member_profile_seen.event_nid IS NULL AND json_type(CAST(member_profile_seen.content AS TEXT), '$.membership') IS NULL)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per member of a page.
    var heat: StatementHeat { .hot }
}

