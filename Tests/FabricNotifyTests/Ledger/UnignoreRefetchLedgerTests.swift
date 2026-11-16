import FabricCore
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Events an unignore refetch places (`sync.unignoreRefetch`, DC 9.9): what a person sent while ignored is old news when
/// the refetch brings it, so its candidate is recorded and never presented, however young its age, while the same
/// message placed by a sync segment is shown.
@Suite(.scratchDirectory)
struct UnignoreRefetchLedgerTests {
    /// The member who was ignored.
    static let bob = try! UserId("@bob:example.org")
    /// The room.
    static let room = try! RoomId("!plans:example.org")

    /// A one-second-old message placed by a refetch page is suppressed as `missedWhileIgnored` and presents nothing;
    /// the next one, placed by a live segment, is shown.
    @Test func aRefetchedMessageIsRecordedAndNeverPresented() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])

        // Act
        try await fixture.sync(Self.room, [.text("$withheld", from: Self.bob, "while ignored")], origin: .pagination(.random(), .unignoreRefetch(Self.room)))
        let refetched = try await fixture.candidate(Self.room, try EventId("$withheld"))
        let presentedAfterRefetch = try await fixture.presented()
        try await fixture.sync(Self.room, [.text("$live", from: Self.bob, "after the unblock")], origin: LedgerOrigins.live())
        let live = try await fixture.candidate(Self.room, try EventId("$live"))

        // Assert
        #expect(refetched?.state == .suppressed(.missedWhileIgnored))
        #expect(presentedAfterRefetch.isEmpty)
        #expect(live?.state == .shown(.individual))
        await fixture.release()
    }

    /// Bob is unignored as of a server time: a young message of his sent before it is never presented, whether a page, a
    /// bootstrap snapshot or the live stream places it first (the server did not wake the client's long poll for it while
    /// he was ignored, so the first sync after the unignore carries it as news); one sent after it is presented.
    @Test func aMessageSentBeforeTheUnignoreIsNeverPresentedWhateverPlacesIt() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        let unignoredAt: Int64 = 1_700_000_100_000
        try await fixture.write(.intent(.random(), .random())) { txn throws(StoreFailure) in
            try UnignoredSenders.record(try txn.intern(Self.bob), before: .known(ServerInstant(milliseconds: unignoredAt)), in: &txn)
        }
        let paged = Self.message("$paged", sentAt: unignoredAt - 1_000)
        let snapshot = Self.message("$snapshot", sentAt: unignoredAt)
        let after = Self.message("$after", sentAt: unignoredAt + 1_000)
        let live = Self.message("$live", sentAt: unignoredAt - 500)
        let liveAfter = Self.message("$liveAfter", sentAt: unignoredAt + 2_000)

        // Act
        try await fixture.sync(Self.room, [paged], origin: .pagination(.random(), .focus))
        try await fixture.sync(Self.room, [snapshot], origin: .job(JobName("bootstrap"), .random()))
        try await fixture.sync(Self.room, [after], origin: .pagination(.random(), .focus))
        try await fixture.sync(Self.room, [live], origin: LedgerOrigins.live())
        try await fixture.sync(Self.room, [liveAfter], origin: LedgerOrigins.live(since: "s2"))
        var states: [String: CandidateState?] = [:]
        for id in ["$paged", "$snapshot", "$after", "$live", "$liveAfter"] {
            states[id] = try await fixture.candidate(Self.room, try EventId(id))?.state
        }

        // Assert
        #expect(states["$paged"] == .some(.suppressed(.missedWhileIgnored)))
        #expect(states["$snapshot"] == .some(.suppressed(.missedWhileIgnored)))
        #expect(states["$after"] != .some(.suppressed(.missedWhileIgnored)))
        #expect(states["$live"] == .some(.suppressed(.missedWhileIgnored)))
        #expect(states["$liveAfter"] == .some(.shown(.individual)))
        await fixture.release()
    }

    /// The unignore's `Date` names a whole second: a message of Bob's sent 999 ms into that second may have been sent
    /// before the server computed the response, so it is never presented, even from the live stream; one sent in the
    /// next second is presented.
    @Test func aMessageSentInTheSecondOfTheUnignoresDateIsNeverPresented() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        let date: Int64 = 1_700_000_100_000
        try await fixture.write(.intent(.random(), .random())) { txn throws(StoreFailure) in
            try UnignoredSenders.record(try txn.intern(Self.bob), before: .known(ServerInstant(milliseconds: date)), in: &txn)
        }
        let sameSecond = Self.message("$sameSecond", sentAt: date + 999)
        let nextSecond = Self.message("$nextSecond", sentAt: date + 1_000)

        // Act
        try await fixture.sync(Self.room, [sameSecond], origin: LedgerOrigins.live())
        try await fixture.sync(Self.room, [nextSecond], origin: LedgerOrigins.live(since: "s2"))
        let first = try await fixture.candidate(Self.room, try EventId("$sameSecond"))?.state
        let second = try await fixture.candidate(Self.room, try EventId("$nextSecond"))?.state

        // Assert
        #expect(first == .suppressed(.missedWhileIgnored))
        #expect(second == .shown(.individual))
        await fixture.release()
    }

    /// A one-second-old text message of Bob's with `origin_server_ts` `sentAt`.
    static func message(_ id: String, sentAt: Int64) -> TestEvent {
        var event = TestEvent.text(id, from: bob, "while ignored")
        event.originTimestamp = sentAt
        return event
    }
}
