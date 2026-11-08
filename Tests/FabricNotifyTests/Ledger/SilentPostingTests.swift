import FabricCore
import FabricNotify
import FabricStore
import FabricTestScratchTesting
import Testing

/// `PostingProfile.silent` (agent access 2.4, CR-W12-59, CR-W12-93): an owner serving agent access on demand with
/// background delivery off decides every candidate as delivery off, so nothing is presented and turning delivery on
/// later never posts what it placed; a standard owner presents the same message.
@Suite(.scratchDirectory)
struct SilentPostingTests {
    /// A live direct message reaches a silent owner: its candidate is `suppressed(.deviceDeliveryOff)` and nothing is
    /// presented, while a standard owner shows it; when a standard owner takes the silent one's store over (delivery
    /// turned on), only a later message is presented, never the one the silent owner placed.
    @Test func silentProfilePostsNothingAndAdvancesTheHorizon() async throws {
        // Arrange
        let alice = try UserId("@alice:example.org")
        let room = try RoomId("!dm:example.org")
        let silent = try await LedgerFixture.make(posting: .silent)
        let standard = try await LedgerFixture.make()
        for fixture in [silent, standard] {
            try await fixture.createRoom(room, members: [alice])
        }

        // Act
        for fixture in [silent, standard] {
            try await fixture.sync(room, [.text("$live", from: alice, "hello", age: 1_000)], origin: LedgerOrigins.live())
        }
        let silentCandidate = try await silent.candidate(room, try EventId("$live"))
        let silentPresented = try await silent.presented()
        let standardCandidate = try await standard.candidate(room, try EventId("$live"))
        let resumed = try await silent.reopened()
        try await resumed.sync(room, [.text("$next", from: alice, "again", age: 1_000)], origin: LedgerOrigins.live(since: "s2"))
        let resumedPresented = try await resumed.presented().count
        let resumedLive = try await resumed.candidate(room, try EventId("$live"))

        // Assert
        #expect(silentCandidate?.state == .suppressed(.deviceDeliveryOff))
        #expect(silentPresented.isEmpty)
        #expect(standardCandidate?.state == .shown(.individual))
        #expect(resumedPresented == 1)
        #expect(resumedLive?.state == .suppressed(.deviceDeliveryOff))
        await resumed.release()
        await standard.release()
    }
}
