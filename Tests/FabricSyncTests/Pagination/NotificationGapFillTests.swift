import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// `sync.notificationGapFill` run by the intent engine against a scripted homeserver, with PN's work rows
/// faked by PN's rules (DC 7.4, PN 1.7.7). The scripted server is a weaker oracle; the integration suite runs
/// the same fills against tuwunel.
@Suite(.serialized, .scratchDirectory)
struct NotificationGapFillTests {
    /// R1-B1 (unit variant): a visible-gap demand fills and closes the gap first; the fill then finds no work
    /// row (PN deletes it with the gap) and succeeds without a request of its own.
    @Test func fillWhoseWorkEndedSucceedsWithoutRequestAgainstScriptedServer() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "rb", head: 41))
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let gap = try #require(try await fixture.shape().gaps.first?.id)
        let intent = try await fixture.createGapFill(gap)
        _ = await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(100)))
        let requestsBefore = await fixture.server.requests(.messages).count

        // Act
        let outcome = try await fixture.run(intent)
        let shape = try await fixture.shape()

        // Assert
        #expect(outcome == .removed || outcome == .succeeded)
        #expect(await fixture.server.requests(.messages).count == requestsBefore)
        #expect(shape.shape.main == [.boundary(.roomStart)] + (0...40).map(ShapeItem.event))
    }

    /// C20 (unit variant): a quarantined delta seals the live end behind a `quarantined` gap whose backward
    /// token is the response's `next_batch` and whose forward token is the request's `since`; the next batch is
    /// appended after the gap, never contiguously; the fill pages from `next_batch` bounded by `since` and
    /// places the quarantined events between the older events and the newer batch in server order.
    @Test func quarantinedDeltaIsPlacedByItsGapFillInScriptedServerOrder() async throws {
        // Arrange
        var room = try ServerRoom(tag: "qg", head: 51)
        let fixture = try await PaginationFixture.make(room)
        try await fixture.createRoom()
        try await fixture.applySync(try room.sync(since: nil, limit: 60, epoch: 1))
        room.head = 61
        await fixture.server.setHead(61)
        let quarantine = QuarantineWrite(account: PaginationFixture.me, anomalies: fixture.anomalies)
        let delta = try QuarantineFixture.joinedDelta(room.room)

        // Act
        let outcome = try await fixture.write { txn throws(StoreFailure) in
            try quarantine.write(
                QuarantinedDelta(
                    delta: delta, failure: .constraint(ConstraintName(kind: .storeInvariant, detail: "test hook")), raw: .plain(Array("{}".utf8)),
                    stream: QuarantineStreamEdges(since: try! SyncToken("t51"), nextBatch: try! SyncToken("t61"), epoch: 1),
                    batch: .incremental(.unobserved)), trace: .random(), in: &txn)
        }
        let sealed = try await fixture.shape()
        let roomID = room.room
        let health = try await fixture.read { snapshot throws(StoreFailure) in try RoomHealthStore.health(of: roomID, in: snapshot) }
        let quarantineRow = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.quarantine(of: .room(roomID)) }
        room.head = 65
        await fixture.server.setHead(65)
        try await fixture.applySync(try room.sync(since: 61, limit: 10, epoch: 1))
        let appended = try await fixture.shape()
        let gap = try #require(appended.gaps.last?.id)
        let fill = try await fixture.run(try await fixture.createGapFill(gap))
        let filled = try await fixture.shape()

        // Assert
        #expect(outcome.timeline.gapsPlaced.count == 1)
        #expect(sealed.shape.main.suffix(2) == [.event(50), .gap(ShapeGap(backward: 61, forward: 51, cause: .quarantined))])
        #expect(appended.shape.main.suffix(6) == [.event(50), .gap(ShapeGap(backward: 61, forward: 51, cause: .limitedSync))] + (61...64).map(ShapeItem.event))
        #expect(appended.gaps.count == 2)
        #expect(fill == .removed || fill == .succeeded)
        #expect(filled.shape.main == [.gap(ShapeGap(backward: 0, forward: nil, cause: .limitedSync))] + (0...64).map(ShapeItem.event))
        #expect(await fixture.server.requests(.messages).map(\.target).allSatisfy { $0.contains("from=t61") && $0.contains("to=t51") })
        guard case .degraded(let record) = health, case .quarantined(let row) = quarantineRow else {
            Issue.record("room not degraded or not quarantined: \(health) \(quarantineRow)")
            return
        }
        #expect(record.reason == .quarantined)
        #expect(row.deltas == 1)
    }

    /// R3-INTEGRITY-03 (unit variant, PN-S46's defective delta): a section the normaliser cannot read (its
    /// `timeline` is a string) carries the user's `m.read` and `m.fully_read` on a quarantined event; the
    /// quarantine applies that residue at once, so both rows exist unresolved before the fill, and the fill's
    /// transaction that places the event resolves them, before the ledger evaluates it.
    @Test func defectiveSectionReceiptResolvesWhenItsGapFillPlacesTheEvent() async throws {
        // Arrange
        var room = try ServerRoom(tag: "qm", head: 51)
        let fixture = try await PaginationFixture.make(room)
        try await fixture.createRoom()
        try await fixture.applySync(try room.sync(since: nil, limit: 60, epoch: 1))
        room.head = 61
        await fixture.server.setHead(61)
        let read = try room.eventID(57)
        let malformed = try QuarantineFixture.defectiveSection(room.room, readUpTo: read)
        let quarantine = QuarantineWrite(account: PaginationFixture.me, anomalies: fixture.anomalies)
        let roomID = room.room

        // Act
        let outcome = try await fixture.write { txn throws(StoreFailure) in
            try quarantine.write(
                QuarantinedDelta(
                    delta: malformed.quarantinedDelta, failure: .constraint(ConstraintName(kind: .storeInvariant, detail: "malformed room section")),
                    raw: .plain(malformed.raw.bytes), stream: QuarantineStreamEdges(since: try! SyncToken("t51"), nextBatch: try! SyncToken("t61"), epoch: 1),
                    batch: .incremental(.unobserved)), trace: .random(), in: &txn)
        }
        let before = try await fixture.read { snapshot throws(StoreFailure) in try ResidueRows(roomID, user: PaginationFixture.me, in: snapshot) }
        let gap = try #require(try await fixture.shape().gaps.last?.id)
        let fill = try await fixture.run(try await fixture.createGapFill(gap))
        let after = try await fixture.read { snapshot throws(StoreFailure) in try ResidueRows(roomID, user: PaginationFixture.me, in: snapshot) }
        let key = try #require(try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(MainKeyProbe.ofEvent, read.rawValue).first })

        // Assert
        #expect(outcome.residue == .applied)
        #expect(before == ResidueRows(receipt: [ResidueRow(event: read.rawValue, resolved: nil)], fullyRead: [ResidueRow(event: read.rawValue, resolved: nil)]))
        #expect(fill == .removed || fill == .succeeded)
        #expect(after == ResidueRows(receipt: [ResidueRow(event: read.rawValue, resolved: key)], fullyRead: [ResidueRow(event: read.rawValue, resolved: key)]))
    }

    /// A definitive rejection of the fill's page makes the gap `unavailable` and the intent succeeds: every end
    /// is visible on the gap row, never a terminal failure (attack R3-INTEGRITY-07).
    @Test func definitiveRejectionMakesGapUnavailableAndTheFillSucceeds() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "dr", head: 41))
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let gap = try #require(try await fixture.shape().gaps.first?.id)
        await fixture.server.script(.messages, .failure(.rejected(.forbidden, status: 403)))
        let intent = try await fixture.createGapFill(gap)

        // Act
        let outcome = try await fixture.run(intent)
        let fill = try await fixture.fill(of: gap)

        // Assert
        #expect(outcome == .removed || outcome == .succeeded)
        #expect(fill?.fill == .unavailable)
        #expect(await fixture.server.requests(.messages).count == 1)
    }

    /// A merge that throws an isolatable failure (a damaged row next to the gap) rolls back to the room's
    /// savepoint, makes the gap `unavailable`, records the room anomaly `quarantined` with its repair, and the
    /// fill succeeds; no event of the page is placed.
    @Test func mergeFaultMakesGapUnavailableAndRecordsQuarantinedAnomaly() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "mf", head: 41))
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let gap = try #require(try await fixture.shape().gaps.first?.id)
        try await fixture.write { txn throws(StoreFailure) in
            try txn.execute(DamageStatement.keyAfterGap, Parameters(gap.value, "$mfe31"), effect: .bookkeeping)
        }
        let intent = try await fixture.createGapFill(gap)
        let payload = NotificationGapFillPayload(intent: intent, room: fixture.room.room)

        // Act
        let response = try await fixture.gapFill.runRemote(.page, payload, trace: .random())
        let kind = fixture.gapFill
        let step = try await fixture.write { txn throws(StoreFailure) in
            switch try kind.record(.page, response, payload, in: &txn) {
            case .succeeded: "succeeded"
            case .next, .awaitObservation, .park, .failed: "not succeeded"
            }
        }
        let fill = try await fixture.fill(of: gap)
        let roomID = fixture.room.room
        let health = try await fixture.read { snapshot throws(StoreFailure) in try RoomHealthStore.health(of: roomID, in: snapshot) }
        let placed = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(PlacedCount.all, NoBindings()).first ?? 0 }

        // Assert
        #expect(response == .committed(.unavailable))
        #expect(step == "succeeded")
        #expect(fill?.fill == .unavailable)
        #expect(placed == 10)
        guard case .degraded(let record) = health else {
            Issue.record("room not degraded: \(health)")
            return
        }
        #expect(record.reason == .quarantined)
    }

    /// Law 19 (unit variant): a page held while another demand closes its gap is discarded by its commit's
    /// check, and a page held while nothing changes is applied to its gap; either way every event is placed
    /// once, in server order.
    @Test func heldPageIsDiscardedWhenItsGapClosedAndAppliedOtherwise() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "dl", head: 31))
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let gap = try #require(try await fixture.shape().gaps.first?.id)
        let controller = fixture.controller
        let target = try VisibleItemTarget(5)
        await fixture.server.hold(.messages)

        // Act
        let delayed = Task { await controller.paginate(.visibleGap(gap, targetVisibleItems: target)) }
        await fixture.server.awaitHeld(.messages, count: 1)
        let fill = try await fixture.run(try await fixture.createGapFill(gap))
        await fixture.server.release(.messages)
        let discarded = await delayed.value
        let afterDiscard = try await fixture.shape()
        let other = try await PaginationFixture.make(try ServerRoom(tag: "dm", head: 31))
        try await other.createRoom()
        try await other.applySync(try other.room.sync(since: nil, limit: 10, epoch: 1))
        let otherGap = try #require(try await other.shape().gaps.first?.id)
        await other.server.hold(.messages)
        let otherController = other.controller
        let held = Task { await otherController.paginate(.visibleGap(otherGap, targetVisibleItems: target)) }
        await other.server.awaitHeld(.messages, count: 1)
        await other.server.release(.messages)
        let applied = await held.value
        let afterApply = try await other.shape()

        // Assert
        #expect(fill == .removed || fill == .succeeded)
        guard case .paged(let stale) = discarded, case .paged(let fresh) = applied else {
            Issue.record("unexpected results \(discarded) \(applied)")
            return
        }
        #expect(stale.stop == .discardedStale)
        #expect(stale.placed == 0)
        #expect(afterDiscard.shape.main == [.boundary(.roomStart)] + (0...30).map(ShapeItem.event))
        #expect(fresh.placed == 21)
        #expect(afterApply.shape.main == [.boundary(.roomStart)] + (0...30).map(ShapeItem.event))
    }

    /// PN-S48 (unit part): the fills start in PN's work-row order, not creation order: the engine reads the kind's
    /// start order, which ranks a two-member room's fill created last ahead of two `other` fills created before it,
    /// and those two oldest first.
    @Test func fillsStartInTheWorkRowsPriorityOrder() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "so", head: 5))
        let first = try await fixture.createGapFill(try GapID(11), priority: .other)
        let second = try await fixture.createGapFill(try GapID(12), priority: .other)
        let pair = try await fixture.createGapFill(try GapID(13), priority: .twoMemberRoom)
        let kind = fixture.gapFill

        // Act
        let order = try await fixture.read { snapshot throws(StoreFailure) in try kind.startOrder(in: snapshot) }

        // Assert
        #expect(order == .ranked([pair, first, second]))
    }
}

/// Room deltas for quarantine tests.
enum QuarantineFixture {
    /// A joined room's delta with nothing but its section: the quarantine write reads the residue from it.
    static func joinedDelta(_ room: RoomId) throws -> RoomDelta {
        RoomDelta(
            room: room, section: .join, state: .after(StateBlock(events: []), scope: .delta),
            timeline: TimelineBatch(events: [], limited: .limited, prevBatch: nil, requestedLimit: try TimelineLimit(10)), receipts: [],
            accountData: [], hints: .none)
    }

    /// A joined room's section whose `timeline` is a string, as the normaliser keeps it for quarantine, carrying
    /// the account's `m.read` receipt and `m.fully_read` marker on `event`.
    static func defectiveSection(_ room: RoomId, readUpTo event: EventId) throws -> MalformedRoom {
        let reader = JSONObject(members: [JSONObject.Member(key: JSONKey(PaginationFixture.me.rawValue), value: ["ts": 1])])
        let receipt: JSONValue = .object(JSONObject(members: [JSONObject.Member(key: JSONKey(event.rawValue), value: ["m.read": .object(reader)])]))
        let section: JSONValue = [
            "timeline": "defective",
            "ephemeral": ["events": [["type": "m.receipt", "content": receipt]]],
            "account_data": ["events": [["type": "m.fully_read", "content": ["event_id": .string(event.rawValue)]]]],
        ]
        let body = SyncBodies.response(rooms: [RoomEntry(group: "join", id: room.rawValue, value: section)])
        let units = try SyncBodies.units(body, frame: try SyncBodies.incremental())
        guard case .rooms(_, let rooms) = try #require(units.first).content, case .malformed(let malformed) = try #require(rooms.first) else {
            throw FixtureFailure.notMalformed
        }
        return malformed
    }

    /// Why a fixture could not be built.
    enum FixtureFailure: Error {
        /// The normaliser read the defective section as a delta.
        case notMalformed
    }
}

/// The account's unthreaded `m.read` receipt rows of a room, by event ID and resolved key.
enum ReadReceiptProbe: StoreQuery {
    /// By room ID and user ID.
    case unthreaded

    /// Room ID and user ID.
    typealias Bindings = Parameters<String, String>
    /// One row.
    typealias Row = ResidueRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT e.event_id, r.resolved_key FROM receipt AS r JOIN room_ref AS rr ON rr.room_nid = r.room_nid
        JOIN user_ref AS u ON u.user_nid = r.user_nid JOIN event_ref AS e ON e.event_nid = r.event_nid
        WHERE rr.room_id = ?1 AND u.user_id = ?2 AND r.raw_type = 'm.read' AND r.thread = 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// A room's `fully_read` rows, by event ID and resolved key.
enum FullyReadProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// One row.
    typealias Row = ResidueRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT e.event_id, f.resolved_key FROM fully_read AS f JOIN room_ref AS rr ON rr.room_nid = f.room_nid
        JOIN event_ref AS e ON e.event_nid = f.event_nid WHERE rr.room_id = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// The residue rows of one room.
struct ResidueRows: Sendable, Equatable {
    /// The `m.read` receipt rows.
    let receipt: [ResidueRow]
    /// The `fully_read` rows.
    let fullyRead: [ResidueRow]

    /// Rows from their parts.
    init(receipt: [ResidueRow], fullyRead: [ResidueRow]) {
        self.receipt = receipt
        self.fullyRead = fullyRead
    }

    /// Both kinds of rows of `room` for `user`.
    init(_ room: RoomId, user: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) {
        receipt = try snapshot.query(ReadReceiptProbe.unthreaded, Parameters(room.rawValue, user.rawValue))
        fullyRead = try snapshot.query(FullyReadProbe.ofRoom, room.rawValue)
    }
}

/// One receipt or marker row.
struct ResidueRow: Sendable, Equatable, SQLRowDecodable {
    /// The event the row names.
    let event: String
    /// Its resolved main-sequence key, when resolved.
    let resolved: [UInt8]?

    /// A row from its parts.
    init(event: String, resolved: [UInt8]?) {
        self.event = event
        self.resolved = resolved
    }

    /// Decodes `event_id, resolved_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.text(0)
        resolved = try row.optionalBlob(1)
    }
}

/// Damages one timeline row for fault tests.
enum DamageStatement: StoreStatement {
    /// Gives an event's item a malformed key (a trailing zero byte) that sorts right after the gap's key.
    case keyAfterGap

    /// The gap, the event ID.
    typealias Bindings = Parameters<Int64, String>

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE timeline_item SET order_key = CAST((SELECT order_key FROM timeline_item WHERE gap_id = ?1) || x'00' AS BLOB)
        WHERE event_nid = (SELECT event_nid FROM event_ref WHERE event_id = ?2)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Counts placed events.
enum PlacedCount: StoreQuery {
    /// Every event item.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM timeline_item WHERE kind = 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
