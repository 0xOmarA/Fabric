import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// PN-T17: the notification gap fill continues until nothing older can notify (PN 1.7.7 rule 4,
/// R2-NOTIFICATIONS-02).
@Suite(.scratchDirectory)
struct GapContinuationTests {
    /// The sender.
    static let alice = try! UserId("@alice:example.org")
    /// The room.
    static let room = try! RoomId("!busy:example.org")

    /// An age in milliseconds.
    static func age(_ milliseconds: Int64?) -> Knowledge<EventAge> {
        EventAge.atReceipt(reportedMilliseconds: milliseconds, window: .unobserved)
    }

    /// The continuation table: continues past 2 pages at `deep` priority; stops at a closed or unavailable gap, at
    /// the own join, at an oldest event older than 7 days and at 50 pages; unknown ages continue to the cap.
    @Test func gapFillContinuesUntilNothingOlderCanNotify() {
        // Arrange
        let day: Int64 = 24 * 60 * 60 * 1_000
        let rows: [(GapPageFacts, GapPriority, GapContinuationDecision)] = [
            (GapPageFacts(gap: .open, ownJoin: .notPlaced, oldestAge: Self.age(60_000), pagesDone: 1), .other, .continues(.other)),
            (GapPageFacts(gap: .open, ownJoin: .notPlaced, oldestAge: Self.age(60_000), pagesDone: 2), .other, .continues(.deep)),
            (GapPageFacts(gap: .open, ownJoin: .notPlaced, oldestAge: Self.age(60_000), pagesDone: 3), .twoMemberRoom, .continues(.deep)),
            (GapPageFacts(gap: .closed, ownJoin: .notPlaced, oldestAge: Self.age(60_000), pagesDone: 1), .other, .ends(.gapClosed)),
            (GapPageFacts(gap: .unavailable, ownJoin: .notPlaced, oldestAge: Self.age(60_000), pagesDone: 1), .other, .ends(.gapUnavailable)),
            (GapPageFacts(gap: .open, ownJoin: .placed, oldestAge: Self.age(60_000), pagesDone: 1), .other, .ends(.reachedOwnJoin)),
            (GapPageFacts(gap: .open, ownJoin: .notPlaced, oldestAge: Self.age(8 * day), pagesDone: 1), .other, .ends(.olderThanNotifyMaxAge)),
            (GapPageFacts(gap: .open, ownJoin: .notPlaced, oldestAge: Self.age(6 * day), pagesDone: 1), .other, .continues(.other)),
            (GapPageFacts(gap: .open, ownJoin: .notPlaced, oldestAge: Self.age(nil), pagesDone: 49), .deep, .continues(.deep)),
            (GapPageFacts(gap: .open, ownJoin: .notPlaced, oldestAge: Self.age(nil), pagesDone: 50), .deep, .ends(.safetyCap)),
        ]

        // Act
        let decisions = rows.map { GapContinuation.decide($0.0, priority: $0.1) }

        // Assert
        #expect(decisions == rows.map(\.2))
    }

    /// A smaller server cap should keep the same coverage, and a combined page should spend
    /// exactly as much of the existing safety budget as the separate pages did.
    @Test func olderBatchesChargeOnlyTheEventsPlaced() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.alice])
        try await fixture.sync(Self.room, [.text("$live", from: Self.alice, "now")], limited: true, origin: LedgerOrigins.live())
        let gap = try #require(try await fixture.gaps(Self.room).first)

        // Act
        var counts: [Int64] = []
        for (page, size) in [1, 1, 300, 60, 128].enumerated() {
            let rows = (0..<size).map { TestEvent.text("$p\(page)_\($0)", from: Self.alice, "old", age: 60_000) }
            try await fixture.page(Self.room, gap: gap, rows, closing: false, origin: LedgerOrigins.gapFill)
            counts += try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }.map(\.pagesDone)
        }

        // Assert
        #expect(counts == [1, 2, 5, 6, 8])
        await fixture.release()
    }

    /// In the ledger: a gap placed after the horizon gets work at `other` priority; each gap-fill page counts, the
    /// third page runs at `deep`; a page whose oldest event is older than 7 days ends the work.
    @Test func gapWorkFollowsTheContinuationRuleThroughPages() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.alice, try UserId("@bob:example.org")])
        try await fixture.sync(Self.room, [.text("$live", from: Self.alice, "now")], limited: true, origin: LedgerOrigins.live())
        let created = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }
        let gap = try #require(try await fixture.gaps(Self.room).first)

        // Act
        var priorities: [GapPriority] = []
        for page in 0..<3 {
            try await fixture.page(Self.room, gap: gap, [.text("$p\(page)", from: Self.alice, "old \(page)", age: 60_000)], closing: false, origin: LedgerOrigins.gapFill)
            priorities += try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }.map(\.priority)
        }
        try await fixture.page(Self.room, gap: gap, [.text("$ancient", from: Self.alice, "ancient", age: 8 * 24 * 60 * 60 * 1_000)], closing: false, origin: LedgerOrigins.gapFill)
        let after = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.gapWork(in: snapshot) }
        let ancient = try await fixture.candidate(Self.room, try EventId("$ancient"))

        // Assert
        #expect(created.map(\.priority) == [.other])
        #expect(priorities == [.other, .deep, .deep])
        #expect(after.isEmpty)
        #expect(ancient?.state == .suppressed(.tooOld))
        await fixture.release()
    }
}
