import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// DC 17's `unread.apply40Rooms` as counted work (DC 11.4, attack R1-P5; docs/TESTING.md rule 4): a sync batch that
/// places one new message in each of 40 rooms costs the counts the same SQLite steps whatever the rooms' unread runs
/// hold, an own receipt costs a recount bounded by the cap whatever the room's history holds, and other users'
/// receipts cost them nothing.
///
/// Each room is joined and takes one limited batch (a gap, then its first message, so the main row has the `gap` flag
/// the rows of a catch-up have); copies of that message are then placed after its newest event, one statement per table
/// (`UnreadWorkStore`), first to the smaller size and, after its pass, to the larger. The first room's counts are rebuilt
/// from primary data after each growth and, the rooms being alike but for their gap, copied to the others with each
/// room's own gap; the first and the last room are audited against a rebuild after each pass. A weaker oracle for the bytes of the events and the seeded rows, exact for the work of the pass, and it
/// keeps the classification of every seeded event out of a unit test. The measured pass runs as the batch applier runs
/// it (DC 4.1): one transaction that merges each room's batch and runs the per-event and per-room projections inside
/// the room's savepoint. The 40-room batch is measured at 110 and 1,100 unread per room (under the cap and over it), and
/// one room at 110, 1,100 and 11,000 (under the cap, and over it at n and 10n): a unit test does not seed 440,000
/// events, and the projection runs room by room, so the two together give DC 17's batch at every size.
@Suite(.scratchDirectory)
struct UnreadApplyWorkTests {
    /// The new message's batch costs the projections exactly the same steps at 110 and 1,100 unread messages in each of
    /// 40 rooms: each main row takes the message as a delta and nothing walks the unread run, under the cap or over it.
    /// The counts stay what a rebuild computes: one more under the cap, the cap's lower bound over it, the gap named.
    @Test func newMessageInFortyRoomsCostsTheSameStepsAtAHundredTenAndElevenHundredUnread() async throws {
        // Arrange
        let sizes = [110, 1_100]
        var steps: [Int: Int64] = [:]
        var counts: [Int: [ScopeCounts]] = [:]
        var audits: [Int: [Bool]] = [:]

        // Act
        var store = try await UnreadWorkStore.seed(rooms: 40, unreadPerRoom: sizes[0])
        for size in sizes {
            try await store.grow(to: size)
            steps[size] = try await store.newMessageSteps()
            counts[size] = try await store.mainCounts()
            audits[size] = try await store.audits()
        }

        // Assert
        #expect(steps[1_100] == steps[110], "\(steps)")
        #expect(counts[110]?.map(\.unread.value) == Array(repeating: 111, count: 40))
        #expect(counts[1_100]?.map(\.unread.value) == Array(repeating: 1_000, count: 40))
        #expect(sizes.allSatisfy { counts[$0]?.allSatisfy(\.unread.namesAGap) == true })
        #expect(sizes.allSatisfy { audits[$0] == [true, true] }, "\(audits)")
    }

    /// A new message costs the projections exactly the same steps in a room of 110, of 1,100 and of 11,000 unread
    /// messages: the row takes it as a delta under the cap and at the cap's lower bound. Counting the scope again would
    /// walk 110 events at the first size and stop at the cap at the other two, so the sizes on both sides of the cap
    /// are what tell the delta from a recount.
    @Test func newMessageCostsTheSameStepsAtAHundredTenElevenHundredAndElevenThousandUnread() async throws {
        // Arrange
        let sizes = [110, 1_100, 11_000]
        var steps: [Int: Int64] = [:]
        var counts: [Int: [ScopeCounts]] = [:]
        var audits: [Int: [Bool]] = [:]

        // Act
        var store = try await UnreadWorkStore.seed(rooms: 1, unreadPerRoom: sizes[0])
        for size in sizes {
            try await store.grow(to: size)
            steps[size] = try await store.newMessageSteps()
            counts[size] = try await store.mainCounts()
            audits[size] = try await store.audits()
        }

        // Assert
        #expect(steps[1_100] == steps[110] && steps[11_000] == steps[110], "\(steps)")
        #expect(counts[110]?.map(\.unread.value) == [111])
        #expect(sizes.dropFirst().allSatisfy { counts[$0]?.map(\.unread.value) == [1_000] })
        #expect(sizes.allSatisfy { counts[$0]?.allSatisfy(\.unread.namesAGap) == true })
        #expect(sizes.allSatisfy { audits[$0] == [true] }, "\(audits)")
    }

    /// An own receipt counts the scope again from its new position, and that costs exactly the same steps in a room of
    /// 1,100 and of 11,000 messages, whether the walk stops at the cap (a receipt at the sixth message) or at the
    /// position (49 messages before the newest). Nothing else of the recount reads the room's history: the own-join
    /// term, whose join no unsigned field classifies here, reads only the user's own member events (`event_member_key`).
    @Test(arguments: [OwnReceiptPlace.sixthMessage, .fortyNineBeforeTheNewest])
    func ownReceiptRecountCostsTheSameStepsAtElevenHundredAndElevenThousandMessages(place: OwnReceiptPlace) async throws {
        // Arrange
        let sizes = [1_100, 11_000]
        var steps: [Int: Int64] = [:]
        var counts: [Int: UnreadCount] = [:]
        var audits: [Int: Bool] = [:]

        // Act
        for size in sizes {
            let store = try await UnreadWorkStore.seed(rooms: 1, unreadPerRoom: size)
            steps[size] = try await store.ownReceiptSteps(atCopy: place.copy(of: size))
            counts[size] = try await store.mainCounts().first?.unread
            audits[size] = try await store.fixture.auditMatches(try UnreadWorkStore.room(0))
        }

        // Assert
        #expect(steps[11_000] == steps[1_100], "\(steps)")
        #expect(sizes.allSatisfy { counts[$0]?.value == place.unread && counts[$0]?.namesAGap == false }, "\(counts)")
        #expect(place == .sixthMessage || sizes.allSatisfy { counts[$0] == .exact(49) }, "\(counts)")
        #expect(audits[1_100] == true && audits[11_000] == true, "\(audits)")
    }

    /// R10: where a conversation's unread messages start (`UnreadStart`, what the New line and the landing read) costs
    /// about the same statement steps with 100 and with 5,000 unread messages: the own-message term uses a bounded
    /// recent slice and the sender index, and the scan after the position stops at the first event that counts.
    /// Notifications check the effective read position on each arrival. Neither
    /// that check nor the New line should walk the unread backlog.
    @Test func whereUnreadStartsCostsTheSameStepsAtAHundredAndFiveThousandUnread() async throws {
        // Arrange
        let sizes = [100, 5_000]
        var steps: [Int: Int64] = [:]
        var positionSteps: [Int: Int64] = [:]
        var found: [Int: Bool] = [:]

        // Act
        for size in sizes {
            let store = try await UnreadWorkStore.seed(rooms: 1, unreadPerRoom: size)
            let room = try UnreadWorkStore.room(0)
            try await store.fixture.receipt(room, from: UnreadFixture.me, at: try EventId("$w0-0"))
            let measured = try await store.fixture.read { snapshot throws(StoreFailure) -> StartCost in
                guard case .interned(let nid) = try snapshot.lookup(room) else {
                    return StartCost(steps: -1, positionSteps: -1, found: false)
                }
                let before = snapshot.statementSteps
                let start = try UnreadStart.first(room: nid, roomId: room, account: UnreadFixture.me, in: snapshot)
                let spent = snapshot.statementSteps - before
                let positionStart = snapshot.statementSteps
                _ = try ReadPosition.effective(room: nid, scope: .main, account: UnreadFixture.me, in: snapshot)
                return StartCost(steps: spent, positionSteps: snapshot.statementSteps - positionStart, found: start != .nothingUnread)
            }
            steps[size] = measured.steps
            positionSteps[size] = measured.positionSteps
            found[size] = measured.found
        }
        print("unread-start-steps: \(sizes.map { "\($0) unread: \(steps[$0] ?? -1) (read position \(positionSteps[$0] ?? -1))" }.joined(separator: "; "))")

        // Assert
        #expect((steps[5_000] ?? .max) <= (steps[100] ?? 0) * 3 / 2, "\(steps)")
        #expect(sizes.allSatisfy { found[$0] == true }, "\(found)")
        #expect((positionSteps[5_000] ?? .max) <= (positionSteps[100] ?? 0) * 3 / 2, "\(positionSteps)")
    }

    /// The newest own message is near the live end. Finding the New line must not decode and sort every earlier
    /// message I sent. A newer reply in a thread does not advance the main room's read position.
    @Test func findingTheFirstUnreadDoesNotWalkMyEntireConversation() async throws {
        // Arrange
        let room = try UnreadWorkStore.room(0)
        let root = try EventId("$own0")
        let expected = try EventId("$firstUnread")
        var steps: [Int64] = []
        var found: [EventId?] = []

        // Act
        for size in [96, 1_024] {
            let fixture = try await UnreadFixture.make()
            try await fixture.join(room)
            var events = (0..<size).map { UnreadEvent.message("$own\($0)", from: UnreadFixture.me) }
            events += [.message(expected.rawValue), .threadReply("$reply", root: root, from: UnreadFixture.me), .message("$newest")]
            try await fixture.sync(room, events, edges: try UnreadEdges.first())
            let result = try await fixture.read { snapshot throws(StoreFailure) -> (Int64, EventId?) in
                guard case .interned(let nid) = try snapshot.lookup(room) else { return (-1, nil) }
                let before = snapshot.statementSteps
                let first = try UnreadStart.firstEvent(room: nid, roomId: room, account: UnreadFixture.me, in: snapshot)
                return (snapshot.statementSteps - before, first)
            }
            steps.append(result.0)
            found.append(result.1)
        }

        // Assert
        print("own-history-start-steps: \(steps)")
        #expect(found == [expected, expected])
        #expect(steps[1] <= steps[0] * 3 / 2)
    }

    /// A recent receipt already beats all my messages. Finding it should not query
    /// and sort all my messages just because they fall outside the recent slice.
    @Test func aRecentReceiptBoundsTheOwnHistoryLookup() async throws {
        // Arrange
        let room = try UnreadWorkStore.room(0)
        let receipt = try EventId("$covered")
        var steps: [Int64] = []
        var matches: [Bool] = []

        // Act
        for size in [96, 1_024] {
            let fixture = try await UnreadFixture.make()
            try await fixture.join(room)
            var events = (0..<size).map { UnreadEvent.message("$own\($0)", from: UnreadFixture.me) }
            events += (0..<55).map { UnreadEvent.message("$other\($0)") }
            events += [.message(receipt.rawValue), .message("$unread")]
            try await fixture.sync(room, events, edges: try UnreadEdges.first())
            try await fixture.receipt(room, from: UnreadFixture.me, at: receipt)
            let result = try await fixture.read { snapshot throws(StoreFailure) -> (Int64, Bool) in
                guard case .interned(let nid) = try snapshot.lookup(room) else { return (-1, false) }
                let before = snapshot.statementSteps
                let read = try ReadPosition.effective(room: nid, scope: .main, account: UnreadFixture.me, in: snapshot)
                guard case .at(let position) = read else { return (-1, false) }
                return (snapshot.statementSteps - before, position.term == .receipt)
            }
            steps.append(result.0)
            matches.append(result.1)
        }

        // Assert
        #expect(matches == [true, true])
        #expect(steps[1] <= steps[0] * 3 / 2, "\(steps)")
    }

    /// Only an older main message is mine. Newer thread replies cross both page boundaries and must not
    /// move the line or prevent the Unreads list from finding the next two main messages.
    @Test func firstUnreadAfterManyThreadRepliesAgreesWithTheUnreadsList() async throws {
        // Arrange
        let fixture = try await UnreadFixture.make()
        let room = try UnreadWorkStore.room(0)
        try await fixture.join(room)
        let root = try EventId("$root")
        let expected = try [EventId("$first"), EventId("$second")]
        var events = [UnreadEvent.message("$prior"), .message(root.rawValue, from: UnreadFixture.me)]
        events += (0..<150).map { .threadReply("$reply\($0)", root: root, from: UnreadFixture.me) }
        events += [.message("$first"), .message("$second")]
        try await fixture.sync(room, events, edges: try UnreadEdges.first())

        // Act
        let result = try await fixture.read { snapshot throws(StoreFailure) -> (EventId?, [EventId]) in
            guard case .interned(let nid) = try snapshot.lookup(room) else { return (nil, []) }
            let first = try UnreadStart.firstEvent(room: nid, roomId: room, account: UnreadFixture.me, in: snapshot)
            let unread = try UnreadStart.unreadEvents(room: nid, roomId: room, account: UnreadFixture.me, limit: 2, in: snapshot)
            return (first, unread)
        }

        // Assert
        #expect(result.0 == expected.first)
        #expect(result.1 == expected)
    }

    /// A page of 50 older messages placed in the gap before a room's first message, which the account's own receipt
    /// names, lies wholly before the read position: it costs the counts (`UnreadCounts`' own steps) the same statement
    /// steps in a room of 100, of 10,000 and of 100,000 messages, since nothing counts the room again, and the counts stay
    /// exactly what they were and what a rebuild computes. Counting the room again, as every page did before 2026-11-16,
    /// walks the room's unread messages down to the position or to the cap of 1,000 (about 44,000 steps a page in the
    /// history profile). The steps of the other projection the store runs (`RelationsIndex`) are printed beside them.
    @Test func aPageOfOlderHistoryCostsTheSameStepsAtAHundredTenThousandAndAHundredThousandMessages() async throws {
        // Arrange
        let sizes = [100, 10_000, 100_000]
        var steps: [Int: Int64] = [:]
        var others: [Int: Int64] = [:]
        var kept: [Int: Bool] = [:]
        var audits: [Int: Bool] = [:]

        // Act
        for size in sizes {
            let store = try await UnreadWorkStore.seed(rooms: 1, unreadPerRoom: size)
            let room = try UnreadWorkStore.room(0)
            try await store.fixture.receipt(room, from: UnreadFixture.me, at: try EventId("$w0-0"))
            let before = try await store.mainCounts()
            let spent = try await store.pageSteps(messages: 50)
            steps[size] = spent[UnreadCounts.name] ?? 0
            others[size] = spent.filter { $0.key != UnreadCounts.name }.values.reduce(0, +)
            kept[size] = try await store.mainCounts() == before
            audits[size] = try await store.fixture.auditMatches(room)
        }
        print("history-page-steps: \(sizes.map { "\($0) messages: counts \(steps[$0] ?? -1), other projections \(others[$0] ?? -1)" }.joined(separator: "; "))")

        // Assert
        #expect(steps[10_000] == steps[100] && steps[100_000] == steps[100], "\(steps)")
        #expect(sizes.allSatisfy { kept[$0] == true }, "\(kept)")
        #expect(sizes.allSatisfy { audits[$0] == true }, "\(audits)")
    }

    /// A page of 50 older messages placed below every stored message of a room with no read position (no own receipt, no
    /// own join placed), whose count is over the cap, leaving a gap below it: the search history fetch's case. It costs
    /// the counts the same statement steps in a room of 2,000, of 10,000 and of 100,000 messages, since nothing counts
    /// the room again (only the row's gap facts are taken again), and the rows equal a rebuild. Before, every such page
    /// counted the newest 1,000 again (about 35,000 steps a page in the history profile).
    @Test func aPageBelowARoomOverTheCapWithNoReadPositionCostsTheSameStepsAtEverySize() async throws {
        // Arrange
        let sizes = [2_000, 10_000, 100_000]
        var steps: [Int: Int64] = [:]
        var kept: [Int: Bool] = [:]
        var audits: [Int: Bool] = [:]

        // Act
        for size in sizes {
            let store = try await UnreadWorkStore.seed(rooms: 1, unreadPerRoom: size)
            let before = try await store.mainCounts()
            let spent = try await store.pageSteps(messages: 50, end: "older")
            steps[size] = spent[UnreadCounts.name] ?? 0
            kept[size] = try await store.mainCounts().map(\.unread) == before.map(\.unread)
            audits[size] = try await store.fixture.auditMatches(try UnreadWorkStore.room(0))
        }
        print("capped-page-steps: \(sizes.map { "\($0) messages: counts \(steps[$0] ?? -1)" }.joined(separator: "; "))")

        // Assert
        #expect(steps[10_000] == steps[2_000] && steps[100_000] == steps[2_000], "\(steps)")
        #expect(sizes.allSatisfy { kept[$0] == true }, "\(kept)")
        #expect(sizes.allSatisfy { audits[$0] == true }, "\(audits)")
    }

    /// Five other users' receipts in each of the 40 rooms of 1,100 unread messages, stored in one transaction with the
    /// projections run room by room, run no projection step: other users' receipts are no input of the counts
    /// (`othersReceipts`, DC 11.4), whatever the rooms hold.
    @Test func otherUsersReceiptsInFortyRoomsRunNoProjectionStep() async throws {
        // Arrange
        let store = try await UnreadWorkStore.seed(rooms: 40, unreadPerRoom: 1_100)

        // Act
        let steps = try await store.foreignReceiptSteps(perRoom: 5)
        let stored = try await store.fixture.receiptRow(try UnreadWorkStore.room(39), user: try UnreadWorkStore.reader(4))

        // Assert
        #expect(steps == 0)
        #expect(stored.map(\.event) == ["$w39-01099"])
    }
}

/// Where `ownReceiptRecountCostsTheSameStepsAtElevenHundredAndElevenThousandMessages` puts the own receipt.
enum OwnReceiptPlace: Sendable, Equatable, CustomTestStringConvertible {
    /// At the sixth message: more than the cap stay unread, so the walk stops at the cap.
    case sixthMessage
    /// 49 messages before the newest: the walk stops at the position.
    case fortyNineBeforeTheNewest

    /// The copy of the first message the receipt names in a room of `size` messages (`UnreadWorkStore.copy`).
    func copy(of size: Int) -> Int {
        switch self {
        case .sixthMessage: 5
        case .fortyNineBeforeTheNewest: size - 50
        }
    }

    /// The unread number after the receipt.
    var unread: Int {
        switch self {
        case .sixthMessage: 1_000
        case .fortyNineBeforeTheNewest: 49
        }
    }

    /// The case's name.
    var testDescription: String {
        switch self {
        case .sixthMessage: "sixth message"
        case .fortyNineBeforeTheNewest: "49 before the newest"
        }
    }
}

extension UnreadCount {
    /// The number, exact or a lower bound.
    fileprivate var value: Int {
        switch self {
        case .exact(let value), .atLeast(let value, _): value
        }
    }

    /// Whether the count is a lower bound that names a gap.
    fileprivate var namesAGap: Bool {
        guard case .atLeast(_, let uncertainty) = self else {
            return false
        }
        return uncertainty.causes.contains { if case .gap = $0 { true } else { false } }
    }
}

/// An `UnreadFixture` store of joined rooms, each with a gap after its read position and `unreadPerRoom` messages from
/// Alice after the gap.
private struct UnreadWorkStore {
    /// The store.
    let fixture: UnreadFixture
    /// Rooms in the batch.
    let rooms: Int
    /// Messages per room.
    private(set) var unreadPerRoom: Int
    /// The number of the newest copy of each room's first message.
    private(set) var lastCopy: Int

    /// Room `index`.
    static func room(_ index: Int) throws -> RoomId {
        try RoomId("!work\(index):example.org")
    }

    /// The ID of copy `copy` (from 1) of room `room`'s first message: five digits, so the IDs of a room's copies sort in
    /// the order they are inserted in and every insert appends to `event_ref`'s index.
    static func copy(_ copy: Int, of room: Int) -> String {
        let digits = String(copy)
        return "$w\(room)-" + String(repeating: "0", count: max(0, 5 - digits.count)) + digits
    }

    /// Reader `index`, a user who is not the account.
    static func reader(_ index: Int) throws -> UserId {
        try UserId("@reader\(index):example.org")
    }

    /// Seeds the rooms: each joined, its first message delivered by a limited batch and `unreadPerRoom - 1` copies placed
    /// after it (`grow(to:)`). The joins and the batches each take one commit, room by room in the room's savepoint.
    static func seed(rooms count: Int, unreadPerRoom: Int) async throws -> UnreadWorkStore {
        let fixture = try await UnreadFixture.make()
        let rooms = try (0..<count).map(room)
        let joins = try rooms.map { room in try RoomEvents.join(RoomEvents.fullSnapshot(UnreadFixture.baseState(of: room)), in: room) }
        try await fixture.write { txn throws(StoreFailure) in
            for delta in joins {
                try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                    _ = try RoomStateIngest(account: UnreadFixture.me).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
                }
            }
        }
        try await fixture.sync(rooms, firsts: try (0..<count).map { try EventId("$w\($0)-0") })
        var store = UnreadWorkStore(fixture: fixture, rooms: count, unreadPerRoom: 1, lastCopy: 0)
        try await store.grow(to: unreadPerRoom)
        return store
    }

    /// Places copies of each room's first message after the room's newest event until it holds `total` messages from
    /// Alice; the first room's counts are rebuilt and copied to the others. A room that holds them already is left as it is.
    mutating func grow(to total: Int) async throws {
        guard total > unreadPerRoom else {
            return
        }
        let first = Int64(lastCopy + 1)
        let last = Int64(lastCopy + total - unreadPerRoom)
        let ids = try (0..<rooms).map(Self.room)
        let firsts = try (0..<rooms).map { try EventId("$w\($0)-0") }
        try await fixture.write { txn throws(StoreFailure) in
            for (index, room) in ids.enumerated() {
                guard case .interned(let reference) = try txn.lookup(firsts[index]), case .interned(let nid) = try txn.lookup(room),
                    let major = try txn.query(WorkNewestKeyQuery.ofRoom, nid).first?.major, (0..<(1 << 56)).contains(major)
                else {
                    throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "room \(index) does not end at a whole major"))
                }
                let base = (try txn.query(WorkLastEventQuery.nid, NoBindings()).first ?? 0) - first + 1
                try txn.execute(WorkReferenceCopies.rows, Parameters(reference.nid, base, first, last, "$w\(index)-"), effect: .bookkeeping)
                try txn.execute(WorkEventCopies.rows, Parameters(reference.nid, base, first, last), effect: .bookkeeping)
                try txn.execute(WorkItemCopies.rows, Parameters(reference.nid, base, first, last, major - first + 1), effect: .bookkeeping)
            }
        }
        let counts = fixture.counts
        try await fixture.write { txn throws(StoreFailure) in
            try counts.rebuildRoom(ids[0], in: &txn)
            for room in ids.dropFirst() {
                guard case .interned(let template) = try txn.lookup(ids[0]), case .interned(let nid) = try txn.lookup(room) else {
                    throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "room not interned"))
                }
                try txn.execute(WorkRowCopies.rows, Parameters(template, nid), effect: .bookkeeping)
            }
        }
        lastCopy = Int(last)
        unreadPerRoom = total
    }

    /// The projection steps of one sync batch placing one more message from Alice in every room.
    mutating func newMessageSteps() async throws -> Int64 {
        let edges = try UnreadEdges.next(since: unreadPerRoom, limit: 20)
        let batches = try (0..<rooms).map { index in
            try ServerOrderedBatch(
                room: try Self.room(index), events: [UnreadEvent.message("$w\(index)-new\(unreadPerRoom)").batchEvent], arrival: .liveSync,
                edges: .sync(edges))
        }
        unreadPerRoom += 1
        return try await fixture.write { txn throws(StoreFailure) in
            for batch in batches {
                try txn.isolated(.room(batch.room)) { txn throws(StoreFailure) in
                    let evidence = ContinuityEvidence.ofSync(edges, eventCount: 1, liveEnd: try TimelineMerge.liveEnd(of: batch.room, in: txn))
                    let outcome = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
                    try ReceiptResolution.resolve(after: outcome, room: batch.room, account: UnreadFixture.me, in: &txn)
                    try txn.runProjections([.perEvent, .perRoom], restrictedTo: .room(batch.room))
                }
            }
            return txn.projectionSteps
        }
    }

    /// The projection steps of one transaction storing `perRoom` other users' `m.read` receipts at every room's newest
    /// message, room by room, as a sync batch's receipts are applied.
    func foreignReceiptSteps(perRoom: Int) async throws -> Int64 {
        let receipts = try (0..<rooms).map { index in
            (try Self.room(index), try Self.receipts(at: Self.copy(unreadPerRoom - 1, of: index), users: try (0..<perRoom).map(Self.reader)))
        }
        return try await fixture.write { txn throws(StoreFailure) in
            for (room, entries) in receipts {
                try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                    try ReceiptIngest(account: UnreadFixture.me).apply(entries, room: room, in: &txn)
                    try txn.runProjections([.perEvent, .perRoom], restrictedTo: .room(room))
                }
            }
            return txn.projectionSteps
        }
    }

    /// The projection steps of one transaction storing the account's own `m.read` receipt at copy `copy` of every
    /// room's first message, room by room, as a sync batch's receipts are applied.
    func ownReceiptSteps(atCopy copy: Int) async throws -> Int64 {
        let receipts = try (0..<rooms).map { index in
            (try Self.room(index), try Self.receipts(at: Self.copy(copy, of: index), users: [UnreadFixture.me]))
        }
        return try await fixture.write { txn throws(StoreFailure) in
            for (room, entries) in receipts {
                try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                    try ReceiptIngest(account: UnreadFixture.me).apply(entries, room: room, in: &txn)
                    try txn.runProjections([.perEvent, .perRoom], restrictedTo: .room(room))
                }
            }
            return txn.projectionSteps
        }
    }

    /// Every room's main counts.
    func mainCounts() async throws -> [ScopeCounts] {
        var counts: [ScopeCounts] = []
        for index in 0..<rooms {
            counts.append(try await fixture.mainCounts(try Self.room(index)))
        }
        return counts
    }

    /// Whether the first and the last room's rows equal a rebuild (one entry when they are the same room).
    func audits() async throws -> [Bool] {
        var audits: [Bool] = []
        for index in Set([0, rooms - 1]).sorted() {
            audits.append(try await fixture.auditMatches(try Self.room(index)))
        }
        return audits
    }

    /// The `m.read` receipts of `users` at `event`, as an `m.receipt` content carries them.
    private static func receipts(at event: String, users readers: [UserId]) throws -> [ReceiptEntry] {
        let users = readers.map { "\"\($0.rawValue)\":{\"ts\":1700000000000}" }.joined(separator: ",")
        let json = "{\"\(event)\":{\"m.read\":{\(users)}}}"
        return ReceiptEntry.entries(of: try EventContentView(try JSONDocument.parse(Array(json.utf8)).root)).compactMap { decoded in
            guard case .valid(let entry, _) = decoded else {
                return nil
            }
            return entry
        }
    }
}

extension UnreadWorkStore {
    /// The projection steps of one page of `messages` older messages from Alice, placed in the gap before the first
    /// room's first message as a pagination response places it, with the receipts it names resolved, in one transaction,
    /// by projection.
    func pageSteps(messages: Int, end: String? = nil) async throws -> [ProjectionName: Int64] {
        let endToken = try end.map { try PaginationToken($0) }
        let room = try Self.room(0)
        let batch = try ServerOrderedBatch(
            room: room, events: (0..<messages).map { UnreadEvent.message("$h\($0)").batchEvent }, arrival: .pagination, edges: .page)
        return try await fixture.write { txn throws(StoreFailure) in
            guard let gap = try txn.query(OldestGapProbe.ofRoom, room.rawValue).first?.gap else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no gap to fill"))
            }
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let outcome = try TimelineMerge.apply(batch, at: .gap(gap, .backward), evidence: .paginationResponse(end: endToken, bound: .toBounded), in: &txn)
                try ReceiptResolution.resolve(after: outcome, room: room, account: UnreadFixture.me, in: &txn)
                try txn.runProjections([.perEvent, .perRoom], restrictedTo: .room(room))
            }
            return txn.projectionStepsByName
        }
    }
}

extension UnreadFixture {
    /// Delivers each room's first message in a limited batch (a gap before it), all rooms in one commit, each merged
    /// and its receipts resolved inside the room's savepoint.
    fileprivate func sync(_ rooms: [RoomId], firsts: [EventId]) async throws {
        let edges = try UnreadEdges.next(since: 0, limit: 1, limited: .limited, prevBatch: 0)
        let batches = try zip(rooms, firsts).map { room, first in
            try ServerOrderedBatch(room: room, events: [UnreadEvent.message(first.rawValue).batchEvent], arrival: .liveSync, edges: .sync(edges))
        }
        try await write { txn throws(StoreFailure) in
            for batch in batches {
                try txn.isolated(.room(batch.room)) { txn throws(StoreFailure) in
                    let evidence = ContinuityEvidence.ofSync(edges, eventCount: 1, liveEnd: try TimelineMerge.liveEnd(of: batch.room, in: txn))
                    let outcome = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
                    try ReceiptResolution.resolve(after: outcome, room: batch.room, account: Self.me, in: &txn)
                }
            }
        }
    }
}

/// The major of the newest key of a room's main sequence.
private enum WorkNewestKeyQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The key.
    typealias Row = WorkKeyRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ti.order_key FROM timeline_item AS ti JOIN timeline_sequence AS s ON s.sequence_id = ti.sequence_id
        WHERE s.room_nid = ?1 AND s.role = 1 ORDER BY ti.order_key DESC LIMIT 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// A key without a fraction, as its major.
private struct WorkKeyRow: Sendable, SQLRowDecodable {
    /// The major: the key's eight bytes with the sign bit flipped (`OrderKey.bytes`).
    let major: Int64

    /// Decodes `order_key`; a key with a fraction is refused.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let bytes = try row.blob(0)
        guard bytes.count == 8 else {
            throw row.failure(0, .outOfRange)
        }
        major = Int64(bitPattern: bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } ^ (1 << 63))
    }
}

/// The greatest event integer.
private enum WorkLastEventQuery: StoreQuery {
    /// One row.
    case nid

    /// None.
    typealias Bindings = NoBindings
    /// The integer.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT coalesce(max(event_nid), 0) FROM event_ref" }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// The `event_ref` rows of a room's copies: copy `i` (`?3` to `?4`) is event `?2 + i`, named `?5` and `i` in five digits
/// (`UnreadWorkStore.copy`), in the first message's (`?1`) room.
private enum WorkReferenceCopies: StoreStatement {
    /// The rows.
    case rows

    /// The first message, the integer before copy 1's, the first and the last copy and the ID prefix.
    typealias Bindings = Parameters<EventNid, Int64, Int64, Int64, String>

    /// The SQL.
    var sql: StaticString {
        """
        WITH RECURSIVE copy(i) AS (SELECT ?3 UNION ALL SELECT i + 1 FROM copy WHERE i < ?4)
        INSERT INTO event_ref (event_nid, event_id, room_nid)
        SELECT ?2 + copy.i, ?5 || printf('%05d', copy.i), r.room_nid FROM copy, event_ref AS r WHERE r.event_nid = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// The `event` rows of a room's copies: copy `i` (`?3` to `?4`) is event `?2 + i` with the first message's (`?1`)
/// columns.
private enum WorkEventCopies: StoreStatement {
    /// The rows.
    case rows

    /// The first message, the integer before copy 1's and the first and the last copy.
    typealias Bindings = Parameters<EventNid, Int64, Int64, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        WITH RECURSIVE copy(i) AS (SELECT ?3 UNION ALL SELECT i + 1 FROM copy WHERE i < ?4)
        INSERT INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction, redacted_by, raw,
                           raw_size, first_arrival, first_commit, timeline_entry)
        SELECT ?2 + copy.i, e.room_nid, e.sender_nid, e.type, e.state_key, e.origin_ts, e.decode, e.redaction, e.redacted_by,
               e.raw, e.raw_size, e.first_arrival, e.first_commit, e.timeline_entry
        FROM copy, event AS e WHERE e.event_nid = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// The main-sequence items of a room's copies: copy `i` (`?3` to `?4`) is event `?2 + i` at major `?5 + i`, in the first
/// message's (`?1`) sequence.
private enum WorkItemCopies: StoreStatement {
    /// The rows.
    case rows

    /// The first message, the integer before copy 1's, the first and the last copy and the major before copy 1's.
    typealias Bindings = Parameters<EventNid, Int64, Int64, Int64, Int64>

    /// The SQL; a major from 0 to 2^56 is stored as `8` and fifteen hex digits once its sign bit is flipped
    /// (`OrderKey.bytes`).
    var sql: StaticString {
        """
        WITH RECURSIVE copy(i) AS (SELECT ?3 UNION ALL SELECT i + 1 FROM copy WHERE i < ?4)
        INSERT INTO timeline_item (sequence_id, order_key, kind, event_nid, gap_id, boundary, inserted_commit)
        SELECT t.sequence_id, unhex('8' || printf('%015X', ?5 + copy.i)), 1, ?2 + copy.i, NULL, NULL, t.inserted_commit
        FROM copy, timeline_item AS t WHERE t.event_nid = ?1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// The count rows of the template room (`?1`) copied to an alike room (`?2`), the main row's oldest gap after the
/// position (`StoredCertainty`, bits 32 to 62) replaced by the room's own one gap.
private enum WorkRowCopies: StoreStatement {
    /// The rows.
    case rows

    /// The template room and the room.
    typealias Bindings = Parameters<RoomNid, RoomNid>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_unread (room_nid, thread, root_nid, unread, notify, highlight, certainty, marked_unread)
        SELECT ?2, u.thread, u.root_nid, u.unread, u.notify, u.highlight,
               CASE WHEN u.certainty >> 32 = 0 THEN u.certainty ELSE (u.certainty & 4294967295) | (g.gap_id << 32) END, u.marked_unread
        FROM room_unread AS u,
             (SELECT g.gap_id FROM timeline_gap AS g JOIN timeline_sequence AS s ON s.sequence_id = g.sequence_id AND s.role = 1
              WHERE s.room_nid = ?2) AS g
        WHERE u.room_nid = ?1
        ON CONFLICT (room_nid, thread, root_nid) DO UPDATE SET
          unread = excluded.unread, notify = excluded.notify, highlight = excluded.highlight, certainty = excluded.certainty,
          marked_unread = excluded.marked_unread
        """
    }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// What finding where unread starts cost in one snapshot.
private struct StartCost: Sendable {
    /// Steps of `UnreadStart.first`.
    let steps: Int64
    /// Steps of the effective read position used by the notification ledger.
    let positionSteps: Int64
    /// Whether it found an unread event.
    let found: Bool
}
