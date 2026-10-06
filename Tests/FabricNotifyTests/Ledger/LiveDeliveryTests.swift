import FabricCore
import FabricNotify
import FabricStore
import FabricTestScratchTesting
import Testing

/// The live path of PN 1.7.4: a message placed by a live sync segment is one individual notification, presented
/// in its own transaction; an own message, a message read before it is shown, and one sent by an ignored user are
/// never shown.
@Suite(.scratchDirectory)
struct LiveDeliveryTests {
    /// The other members.
    static let alice = try! UserId("@alice:example.org")
    /// A third member.
    static let bob = try! UserId("@bob:example.org")
    /// The room.
    static let room = try! RoomId("!group:example.org")

    /// A message from another member in a live segment is presented once, as a message notification of its room.
    @Test func liveMessageIsPresentedOnceInItsOwnTransaction() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.alice, Self.bob])

        // Act
        try await fixture.sync(Self.room, [.text("$m1", from: Self.alice, "hello")], origin: LedgerOrigins.live())
        let candidate = try await fixture.candidate(Self.room, try EventId("$m1"))
        let presented = try await fixture.presented()

        // Assert
        #expect(candidate?.state == .shown(.individual))
        #expect(candidate?.arrival == .live)
        #expect(presented.count == 1)
        #expect(presented.first?.row.state == .pending)
        #expect(presented.first?.request?.category == .message)
        guard case .message(_, .userId(let sender), .text(let preview))? = presented.first?.request?.text else {
            Issue.record("expected a message text, got \(String(describing: presented.first?.request?.text))")
            return
        }
        #expect(sender == Self.alice)
        #expect(preview == UserText("hello"))
        await fixture.release()
    }

    /// The user's own message is never a candidate, and a message covered by the user's receipt in the same
    /// transaction is suppressed before it is shown.
    @Test func ownAndAlreadyReadMessagesAreNeverShown() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.alice])
        try await fixture.sync(Self.room, [.text("$a1", from: Self.alice, "first")], origin: LedgerOrigins.live())

        // Act
        try await fixture.sync(Self.room, [.text("$a2", from: Self.alice, "second"), .text("$own", from: LedgerFixture.me, "mine")], origin: LedgerOrigins.live())
        let candidates = try await fixture.candidates(Self.room)
        let first = try await fixture.candidate(Self.room, try EventId("$a1"))
        let second = try await fixture.candidate(Self.room, try EventId("$a2"))
        let presented = try await fixture.presented()

        // Assert
        #expect(candidates.count == 2)
        #expect(first?.state == .withdrawn(.ownLaterEvent))
        #expect(second?.state == .suppressed(.readBeforeShown))
        #expect(presented.map(\.row.state) == [.withdrawn])
        await fixture.release()
    }
}
