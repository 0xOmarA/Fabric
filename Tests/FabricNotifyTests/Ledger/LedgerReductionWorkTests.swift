import FabricCore
import FabricNotify
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import Testing

/// The reductions of a segment that marks every room, as counted work (PN 1.7.4 step 5; backbone 9.1; BB-A22;
/// docs/TESTING.md rule 4): a response whose device-list or receipt changes touch every room reduces every room's
/// open candidates in one transaction, so that transaction must cost each candidate a bounded read, never the
/// account's other rooms or every stored event again.
///
/// Two counts guard it. The projection steps grow at most linearly with the rooms, so no room's work reads another
/// room's rows. The open-candidate rows the ledger's per-room steps read (`LedgerMemory.candidateRowsRead`) are
/// exactly the marked rooms' open candidates, each read once by its reductions: the re-evaluation reads a room's
/// candidates only for a decryption or arrived context, which a trust or receipt mark is not. Reading every
/// candidate a second time is a constant factor that a linear bound cannot see (the regression e7aaa5b8 fixed, about
/// 180 ms in the wall-clock suite this replaces); the exact count doubles under it. Reading each candidate's stored
/// event once more, the other half of that regression, leaves both counts alone, so a third count guards it: the
/// statement runs of the projection pass, a fixed set per marked room (11 across the projections today), grow by at
/// most `statementsPerAddedRoom` per added room, which one statement per candidate (a room's 10 more) exceeds.
@Suite(.scratchDirectory)
struct LedgerReductionWorkTests {
    /// The statement runs the projection pass may add per marked room: the 11 of the projections' fixed per-room
    /// reads and writes with room to spare, fewer than the 21 a statement per candidate makes.
    static let statementsPerAddedRoom = 15

    /// A main-timeline arrival after the existing alerts changes none of them.
    /// When a receipt actually covers a prefix, exactly that prefix is withdrawn.
    @Test func anArrivalDoesNotDecodeEveryOpenNotification() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let rooms = try await ReductionWorkload.prepare(fixture, rooms: 0..<1)
        let room = try #require(rooms.first)
        let before = fixture.ledger.memory.candidateRowsRead

        // Act
        let next = TestEvent.text("$later", from: ReductionWorkload.bob, "another message")
        try await fixture.syncMany([RoomTimeline(room: room, events: [next], limited: false)], origin: LedgerOrigins.live(since: "next"))
        let read = fixture.ledger.memory.candidateRowsRead - before
        let arrived = try await ReductionWorkload.outcome(rooms, in: fixture)
        _ = try await ReductionWorkload.markEveryRoom(rooms, coveringInFirstRoom: 4, in: fixture)
        let settled = try await ReductionWorkload.outcome(rooms, in: fixture)
        await fixture.release()

        // Assert
        #expect(read == 0)
        #expect(arrived == ReductionOutcome(shown: 11, withdrawnByReceipt: 0))
        #expect(settled == ReductionOutcome(shown: 7, withdrawnByReceipt: 4))
    }

    /// The new message has no read coverage of its own. In the same sync an
    /// earlier alert is redacted or covered by my read receipt.
    @Test(arguments: [false, true])
    func anArrivalStillWithdrawsRedactedAndReadAlertsInTheSameCommit(redact: Bool) async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let room = try RoomId("!mixed:example.org")
        let sender = ReductionWorkload.alice
        try await fixture.createRoom(room, members: [sender])
        let read = TestEvent.text("$read", from: sender, "Read")
        let removed = TestEvent.text("$removed", from: sender, "Remove")
        let next = TestEvent.text("$new", from: sender, "Keep")
        try await fixture.sync(room, [read, removed], origin: LedgerOrigins.live())

        // Act
        try await fixture.sync(room, [next], origin: LedgerOrigins.live(since: "later")) { txn throws(StoreFailure) in
            if !redact {
                try ReceiptWithdrawalScopeTests.moveReceipt(room, to: read.id, in: &txn)
            } else if case .interned(let ref) = try txn.lookup(removed.id) {
                try txn.execute(TestEventWrite.redact, ref.nid, effect: .changes([.redactions: [.event(room, removed.id)], .timeline: [.event(room, removed.id)]]))
            }
        }
        let covered = try await fixture.candidate(room, read.id)?.state
        let redacted = try await fixture.candidate(room, removed.id)?.state
        let live = try await fixture.candidate(room, next.id)?.state
        await fixture.release()

        // Assert
        #expect(covered == (redact ? .shown(.individual) : .withdrawn(.receipt)))
        #expect(redacted == (redact ? .withdrawn(.redacted) : .shown(.individual)))
        #expect(live == .shown(.individual))
    }

    /// A reply from my other device and a new main message land together.
    /// The reply covers the thread alert, but neither of the two main alerts.
    @Test func anOwnThreadReplyAndAMainArrivalKeepTheirSeparateReadPositions() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let room = try RoomId("!thread:example.org")
        let sender = ReductionWorkload.alice
        try await fixture.createRoom(room, members: [sender])
        let root = TestEvent.text("$root", from: sender, "Topic")
        let reply = TestEvent.text("$reply", from: sender, "Reply", mentions: [LedgerFixture.me], thread: root.id)
        try await fixture.sync(room, [root, reply], origin: LedgerOrigins.live())
        let initial = try await fixture.candidate(room, reply.id)?.state

        // Act
        let mine = TestEvent.text("$mine", from: LedgerFixture.me, "Thanks", thread: root.id)
        let next = TestEvent.text("$next", from: sender, "Next")
        try await fixture.sync(room, [mine, next], origin: LedgerOrigins.live(since: "later"))
        let topic = try await fixture.candidate(room, root.id)?.state
        let inThread = try await fixture.candidate(room, reply.id)?.state
        let live = try await fixture.candidate(room, next.id)?.state
        await fixture.release()

        // Assert
        #expect(initial == .shown(.individual))
        #expect(topic == .shown(.individual))
        #expect(inThread == .withdrawn(.ownLaterEvent))
        #expect(live == .shown(.individual))
    }

    /// One account of rooms of 10 shown live candidates is reduced by a segment marking every room while it holds 4
    /// rooms and again once it holds 40; each segment also moves the user's receipt in the first room over 4 more
    /// messages. The first segment reads the 40 open candidates once, the second the 396 still open (the first room's
    /// 4 withdrawn ones are closed), the segments' projection steps grow at most linearly with the rooms (within one
    /// step per room of the larger account, for the B-tree levels its tables gain), the 36 added rooms add at most 15
    /// statement runs each to the projection pass, and at the end exactly the 8 covered candidates are withdrawn while
    /// the other 392 stay shown.
    @Test func segmentMarkingEveryRoomReadsEachOpenCandidateOnceInStepsLinearInTheRooms() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let small = try await ReductionWorkload.prepare(fixture, rooms: 0..<4)
        var work: [Int: ReductionWork] = [:]

        // Act
        work[4] = try await ReductionWorkload.markEveryRoom(small, coveringInFirstRoom: 4, in: fixture)
        let large = try await small + ReductionWorkload.prepare(fixture, rooms: 4..<40)
        work[40] = try await ReductionWorkload.markEveryRoom(large, coveringInFirstRoom: 8, in: fixture)
        let verdict = try await WorkScaling.expectAtMostLinear(sizes: [4, 40], tolerance: 40) { rooms in
            try #require(work[rooms]).projectionSteps
        }
        let addedStatements = try #require(work[40]).projectionStatements - (try #require(work[4]).projectionStatements)
        let outcome = try await ReductionWorkload.outcome(large, in: fixture)
        await fixture.release()

        // Assert
        #expect(work[4]?.candidateRowsRead == Int64(4 * ReductionWorkload.eventsPerRoom))
        #expect(work[40]?.candidateRowsRead == Int64(40 * ReductionWorkload.eventsPerRoom - 4))
        #expect(verdict.violations == [], "\(verdict.samples)")
        #expect(addedStatements <= Int64(36 * Self.statementsPerAddedRoom), "\(work)")
        #expect(outcome == ReductionOutcome(shown: 40 * ReductionWorkload.eventsPerRoom - 8, withdrawnByReceipt: 8))
    }
}
