import FabricCore
import FabricNotify
import FabricStore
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
}
