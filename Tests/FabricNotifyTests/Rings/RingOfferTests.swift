import FabricCore
import FabricNotify
import FabricStore
import FabricTestScratchTesting
import Testing

/// ES 1.4.7's Calls row in the ledger (CR-W12-74, N03): a ring's Answer and Decline send `m.call.*` events, which an
/// account not offered calls (a guest on a server not known to advertise v1.2) may not send, so its live invite is
/// presented as a silent "Call from" in the messages lane with no ring; an account offered calls is rung as before.
@Suite(.scratchDirectory)
struct RingOfferTests {
    /// The caller.
    static let caller = try! UserId("@caller:example.org")
    /// A direct room.
    static let room = try! RoomId("!dm:example.org")
    /// The homeserver's time when the invite arrives.
    static let start = ServerInstant(milliseconds: 1_700_000_000_000)

    /// A live invite rings with Answer and Decline only for an account whose calls are answerable; for one not offered
    /// calls it is one silent "Call from" notification (the `missedCall` category, with Call Back) and no ring row.
    @Test(arguments: [RingOfferCase.answerable, .notOffered])
    func liveInviteRingsOnlyWhereTheAccountMayAnswer(_ entry: RingOfferCase) async throws {
        // Arrange
        let fixture = try await LedgerFixture.make(incomingCalls: FixedCallOffer(availability: entry.availability))
        fixture.homeserver.set(Self.start)
        try await fixture.createRoom(Self.room, members: [Self.caller])

        // Act
        try await fixture.sync(Self.room, [CallEvents.invite("$invite", from: Self.caller, call: "c1", lifetime: 60_000, age: 1_000)], origin: LedgerOrigins.live())
        let ring = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.ring(room: Self.room, callId: "c1", in: snapshot) }
        let presented = try await fixture.presented()
        await fixture.release()

        // Assert
        #expect((ring != nil) == entry.rings)
        #expect(presented.map(\.request?.category) == [entry.category])
        #expect(presented.map(\.row.lane) == [entry.lane])
        #expect(presented.map(\.request?.sound) == [entry.sound])
    }
}

/// One account's answer to whether a ring can be answered, and what the ledger presents for a live invite.
struct RingOfferCase: Sendable, CustomTestStringConvertible {
    /// A full account, or a guest on a server advertising v1.2.
    static let answerable = RingOfferCase(availability: .answerable, rings: true, category: .ring, lane: .ringing, sound: .ring)
    /// A guest on a server not known to advertise v1.2.
    static let notOffered = RingOfferCase(availability: .notOffered, rings: false, category: .missedCall, lane: .messages, sound: NotificationSound.none)

    /// What the account's offer answers.
    let availability: IncomingCallAvailability
    /// Whether a ring row is written.
    let rings: Bool
    /// The presented notification's category.
    let category: NotificationCategory
    /// Its lane.
    let lane: PresentLane
    /// Its sound.
    let sound: NotificationSound

    /// The case, for the test's name.
    var testDescription: String {
        availability == .answerable ? "answerable" : "not offered"
    }
}

/// An offer that answers the same for every transaction.
struct FixedCallOffer: IncomingCallOffer {
    /// The answer.
    let availability: IncomingCallAvailability

    /// `availability`.
    func availability(in txn: borrowing WriteTransaction) throws(StoreFailure) -> IncomingCallAvailability {
        availability
    }
}
