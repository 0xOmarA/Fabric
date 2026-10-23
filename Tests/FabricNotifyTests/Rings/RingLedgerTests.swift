import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
import FabricTestScratchTesting
import Testing

/// Rings in the ledger (PN 1.9, PN-T15): a live invite rings in the ring lane with Fabric's ring sound for its
/// plausibility-bounded remaining lifetime, its end is persisted on the homeserver's clock and honoured by a new
/// owner, and a hangup ends it with a missed call.
@Suite(.scratchDirectory)
struct RingLedgerTests {
    /// The caller.
    static let caller = try! UserId("@caller:example.org")
    /// A direct room.
    static let room = try! RoomId("!dm:example.org")
    /// The homeserver's time when the invite arrives.
    static let start = ServerInstant(milliseconds: 1_700_000_000_000)

    /// PN-T15: a live invite of 60 s lifetime with an implausible age of 70 s rings 50 s; its end is the homeserver
    /// time of the response plus 50 s; a new owner whose first `Date` is 20 s later continues it for 30 s.
    @Test func ringDurationIgnoresImplausibleAge() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        fixture.homeserver.set(Self.start)
        try await fixture.createRoom(Self.room, members: [Self.caller])

        // Act
        try await fixture.sync(Self.room, [CallEvents.invite("$invite", from: Self.caller, call: "c1", lifetime: 60_000, age: 70_000)], origin: LedgerOrigins.live())
        let ring = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.ring(room: Self.room, callId: "c1", in: snapshot) }
        let presented = try await fixture.presented()
        let resumed = try await fixture.write(.ownership) { txn throws(StoreFailure) in
            try fixture.ledger.resumeRings(homeserverNow: .known(Self.start.advanced(by: .seconds(20))), in: &txn)
        }

        // Assert
        #expect(ring?.state == .ringing)
        #expect(ring?.endsAt == Self.start.advanced(by: .seconds(50)))
        #expect(presented.count == 1)
        #expect(presented.first?.row.lane == .ringing)
        #expect(presented.first?.request?.category == .ring)
        #expect(presented.first?.request?.sound == .ring)
        #expect(resumed.map(\.remaining) == [.seconds(30)])
        await fixture.release()
    }

    /// PN 1.9 "Encrypted DM": an encrypted invite (60 s lifetime, 1 s old) whose key comes 20 s after its receipt,
    /// after the 8 s grace presented its placeholder, withdraws the placeholder and rings for the lifetime left since
    /// the invite's receipt: its end is the key response's homeserver time plus 39 s, not plus the 59 s a ring
    /// counted from the key's response would get. Every pass runs at a pinned instant on the monotonic clock (the
    /// grace pass when the grace falls due, the key's pass 20 s after the receipt), so the time the test itself takes
    /// never shortens the ring.
    @Test func lateKeyRingAfterItsPlaceholderEndsFromTheInvitesReceipt() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let received = ContinuousClock.now
        let keyArrives = Self.start.advanced(by: .seconds(20))
        fixture.homeserver.set(Self.start)
        try await fixture.createRoom(Self.room, members: [Self.caller])
        try await fixture.sync(Self.room, [.encrypted("$invite", from: Self.caller, age: 1_000)], origin: LedgerOrigins.live(), receivedAt: received)
        let graces = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.pendingDeadlines(in: snapshot) }
        try await fixture.write(.job(NotificationLedger.deadlinesJob, .random()), now: received.advanced(by: .seconds(8))) { txn throws(StoreFailure) in
            try fixture.ledger.deadlinesDue(graces, in: &txn)
        }
        let placeholder = try await fixture.presented()
        fixture.homeserver.set(keyArrives)

        // Act
        try await fixture.decrypt(
            Self.room, try EventId("$invite"), type: "m.call.invite", content: CallEvents.inviteContent("c1", lifetime: 60_000), at: received.advanced(by: .seconds(20)))
        let ring = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.ring(room: Self.room, callId: "c1", in: snapshot) }
        let presented = try await fixture.presented()

        // Assert
        #expect(placeholder.map { $0.request?.category } == [.placeholder])
        #expect(ring?.state == .ringing)
        #expect(ring?.endsAt == keyArrives.advanced(by: .seconds(39)))
        #expect(presented.map(\.row.state) == [.withdrawn, .pending])
        #expect(presented.last?.request?.category == .ring)
        await fixture.release()
    }

    /// A new owner that first learns the homeserver's time after less than 10 s of ring are left ends the ring as
    /// expired, withdraws it and adds a missed call.
    @Test func newOwnerAfterTheEndExpiresTheRingWithAMissedCall() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        fixture.homeserver.set(Self.start)
        try await fixture.createRoom(Self.room, members: [Self.caller])
        try await fixture.sync(Self.room, [CallEvents.invite("$invite", from: Self.caller, call: "c1", lifetime: 60_000, age: 1_000)], origin: LedgerOrigins.live())

        // Act
        let resumed = try await fixture.write(.ownership) { txn throws(StoreFailure) in
            try fixture.ledger.resumeRings(homeserverNow: .known(Self.start.advanced(by: .seconds(55))), in: &txn)
        }
        let ring = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.ring(room: Self.room, callId: "c1", in: snapshot) }
        let presented = try await fixture.presented()

        // Assert
        #expect(resumed.isEmpty)
        #expect(ring?.state == .ended)
        #expect(ring?.outcome == .expired)
        #expect(presented.map(\.row.state) == [.withdrawn, .pending])
        #expect(presented.last?.request?.category == .missedCall)
        await fixture.release()
    }

    /// The caller hanging up stops the ring and adds one silent missed call; an answer from another own device stops
    /// it with nothing added.
    @Test func hangupLeavesAMissedCallAndAnAnswerElsewhereDoesNot() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        fixture.homeserver.set(Self.start)
        try await fixture.createRoom(Self.room, members: [Self.caller])
        try await fixture.sync(Self.room, [CallEvents.invite("$i1", from: Self.caller, call: "c1")], origin: LedgerOrigins.live())
        try await fixture.sync(Self.room, [CallEvents.invite("$i2", from: Self.caller, call: "c2")], origin: LedgerOrigins.live())

        // Act
        try await fixture.sync(Self.room, [CallEvents.hangup("$h1", from: Self.caller, call: "c1")], origin: LedgerOrigins.live())
        try await fixture.sync(Self.room, [CallEvents.answer("$a2", from: LedgerFixture.me, call: "c2")], origin: LedgerOrigins.live())
        let first = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.ring(room: Self.room, callId: "c1", in: snapshot) }
        let second = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.ring(room: Self.room, callId: "c2", in: snapshot) }
        let presented = try await fixture.presented()

        // Assert
        #expect(first?.outcome == .callerEnded)
        #expect(second?.outcome == .answeredElsewhere)
        #expect(presented.filter { $0.request?.category == .missedCall }.count == 1)
        #expect(presented.filter { $0.row.lane == .ringing }.map(\.row.state) == [.withdrawn, .withdrawn])
        #expect(presented.first { $0.request?.category == .missedCall }?.request?.sound == NotificationSound.none)
        await fixture.release()
    }

    /// PN 1.9 "Encrypted DM": an encrypted invite whose key comes 20 s after its receipt, so after the 8 s grace
    /// presented the DM placeholder, replaces the placeholder with a ring for the rest of its lifetime counted from
    /// the invite's receipt: 60 s less its 1 s age less the 20 s since receipt, so the ring ends 59 s after the
    /// invite's response on the homeserver's clock, not 59 s after the key's.
    @Test func keyAfterTheGraceRingsForTheLifetimeLeftSinceTheInvitesReceipt() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let received = ContinuousClock.now
        fixture.homeserver.set(Self.start)
        try await fixture.createRoom(Self.room, members: [Self.caller])
        try await fixture.sync(Self.room, [.encrypted("$invite", from: Self.caller, age: 1_000)], origin: LedgerOrigins.live(), receivedAt: received)
        let graces = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.pendingDeadlines(in: snapshot) }
        try await fixture.write(.job(NotificationLedger.deadlinesJob, .random())) { txn throws(StoreFailure) in
            try fixture.ledger.deadlinesDue(graces, in: &txn)
        }
        let placeholder = try await fixture.candidate(Self.room, try EventId("$invite"))
        let shown = try await fixture.presented()
        fixture.homeserver.set(Self.start.advanced(by: .seconds(20)))

        // Act
        try await fixture.decrypt(Self.room, try EventId("$invite"), type: "m.call.invite", content: CallEvents.inviteContent("c1"), at: received.advanced(by: .seconds(20)))
        let ring = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.ring(room: Self.room, callId: "c1", in: snapshot) }
        let presented = try await fixture.presented()

        // Assert
        #expect(placeholder?.state == .placeholderShown)
        #expect(ring?.state == .ringing)
        #expect(ring?.endsAt == Self.start.advanced(by: .seconds(59)))
        #expect(shown.map(\.request?.category) == [.placeholder])
        #expect(presented.map(\.row.state) == [.withdrawn, .pending])
        #expect(presented.last?.request?.category == .ring)
        #expect(presented.last?.request?.sound == .ring)
        await fixture.release()
    }
}
