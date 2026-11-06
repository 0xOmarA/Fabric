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

    /// PN-S16, under each sender skew of C106: in an encrypted DM five messages and an invite of 60 s lifetime arrive
    /// in one live response observed for 15 s with every key missing, and the keys arrive in one transaction 2 s after
    /// the response, inside the 8 s decryption grace, which never fired. Nothing was presented before the keys; then
    /// the invite rings in the ring lane, which the poster passes before the message lane, with the ring sound, and each
    /// message is presented in the message lane; no placeholder was ever decided and no grace is left. The ring ends on
    /// the homeserver's clock at the response's instant plus the lifetime less the invite's age bounded at 10 s: 12 s
    /// (unskewed) and 82 s (+70 s, cut by the window) give 50 s, −288 s (−300 s, clamped at zero) gives 60 s.
    @Test(arguments: InviteSkew.allCases)
    func keyInsideTheGraceRingsBeforeTheBatchsMessages(_ skew: InviteSkew) async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let received = fixture.instants.now
        fixture.homeserver.set(Self.start)
        try await fixture.createRoom(Self.room, members: [Self.caller])
        let messages = (1...5).map { TestEvent.encrypted("$m\($0)", from: Self.caller, age: 13_000) }
        let invite = TestEvent.encrypted("$invite", from: Self.caller, age: skew.inviteAge)
        try await fixture.sync(Self.room, messages + [invite], origin: LedgerOrigins.stream(.continuous(span: .seconds(15))), receivedAt: received)
        let waiting = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.pendingDeadlines(in: snapshot) }
        let beforeTheKeys = try await fixture.presented()
        fixture.homeserver.set(Self.start.advanced(by: .seconds(2)))
        let plaintexts = messages.enumerated().map { DecryptedEvent(id: $1.id, type: "m.room.message", content: ["msgtype": "m.text", "body": .string("message \($0)")]) }
            + [DecryptedEvent(id: invite.id, type: "m.call.invite", content: CallEvents.inviteContent("c1"))]

        // Act
        try await fixture.decryptTogether(Self.room, plaintexts, at: received.advanced(by: .seconds(2)))
        let ring = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.ring(room: Self.room, callId: "c1", in: snapshot) }
        let presented = try await fixture.presented()
        let left = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.pendingDeadlines(in: snapshot) }

        // Assert
        #expect(waiting.filter { if case .decryptionGrace = $0 { true } else { false } }.count == 6)
        #expect(beforeTheKeys.isEmpty)
        #expect(ring?.state == .ringing)
        #expect(ring?.endsAt == Self.start.advanced(by: skew.ringEndsAfter))
        #expect(presented.filter { $0.row.lane == .ringing }.map(\.request?.category) == [.ring])
        #expect(presented.filter { $0.row.lane == .ringing }.map(\.request?.sound) == [.ring])
        #expect(presented.filter { $0.row.lane == .messages }.map(\.request?.category) == Array(repeating: .message, count: 5))
        #expect(presented.allSatisfy { $0.row.state == .pending })
        #expect(!left.contains { if case .decryptionGrace = $0 { true } else { false } })
        await fixture.release()
    }

    /// PN 1.9 "Encrypted DM" (PN-T15's late key): an encrypted invite whose key comes 20 s after its receipt, so
    /// after the grace expiry 8 s after the receipt presented the DM placeholder, replaces the placeholder with a ring
    /// for the rest of its lifetime counted from the invite's receipt: 60 s less its 1 s age less the 20 s since
    /// receipt, so the ring ends 59 s after the invite's response on the homeserver's clock, not 59 s after the key's.
    /// Every transaction commits at an instant the test names (receipt, receipt + 8 s, receipt + 20 s).
    @Test func keyAfterTheGraceRingsForTheLifetimeLeftSinceTheInvitesReceipt() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        let received = fixture.instants.now
        fixture.homeserver.set(Self.start)
        try await fixture.createRoom(Self.room, members: [Self.caller])
        try await fixture.sync(Self.room, [.encrypted("$invite", from: Self.caller, age: 1_000)], origin: LedgerOrigins.live(), receivedAt: received)
        let graces = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.pendingDeadlines(in: snapshot) }
        try await fixture.write(.job(NotificationLedger.deadlinesJob, .random()), now: received.advanced(by: .seconds(8))) { txn throws(StoreFailure) in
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
        #expect(presented.first?.row.identifier == shown.first?.row.identifier)
        #expect(presented.last?.request?.category == .ring)
        #expect(presented.last?.request?.sound == .ring)
        await fixture.release()
    }
}

/// The invite ages of PN-S16's sender skews (C106): the invite was 12 s old when its response was sent, and a sender
/// whose clock runs slow adds 70 s to that, one whose clock runs fast takes 300 s off it.
enum InviteSkew: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The age as it is.
    case unskewed
    /// 70 s too old.
    case slowSender
    /// 300 s too young.
    case fastSender

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// `unsigned.age` in milliseconds.
    var inviteAge: Int64 {
        switch self {
        case .unskewed: 12_000
        case .slowSender: 82_000
        case .fastSender: -288_000
        }
    }

    /// How long after the response's instant on the homeserver's clock the ring ends: the 60 s lifetime less the age,
    /// clamped to the 15 s window and to zero and bounded at 10 s.
    var ringEndsAfter: Duration {
        switch self {
        case .unskewed, .slowSender: .seconds(50)
        case .fastSender: .seconds(60)
        }
    }
}

/// One event's clear text as its key reveals it.
struct DecryptedEvent: Sendable {
    /// The event.
    let id: EventId
    /// Its clear type.
    let type: String
    /// Its clear content.
    let content: JSONValue
}

extension LedgerFixture {
    /// Makes every event of `events` decrypt as given in one transaction whose receipt and decision instant is
    /// `instant`, as one to-device batch of room keys lets several events of a room decrypt together.
    func decryptTogether(_ room: RoomId, _ events: [DecryptedEvent], at instant: ContinuousClock.Instant) async throws {
        var nids: [EventNid] = []
        for event in events {
            let nid = try await read { snapshot throws(StoreFailure) -> EventNid? in
                guard case .interned(let reference) = try snapshot.lookup(event.id) else {
                    return nil
                }
                return reference.nid
            }
            guard let nid else {
                throw LedgerFixtureFailure.unplaced(event.id)
            }
            plaintext.decrypt(nid, type: event.type, content: event.content)
            nids.append(nid)
        }
        let decrypted = Array(zip(nids, events.map(\.id)))
        try await write(.commandImport(.random()), receivedAt: instant, now: instant) { txn throws(StoreFailure) in
            for (nid, id) in decrypted {
                try txn.execute(TestEventWrite.touch, nid, effect: .changes([.decryption: [.event(room, id)]]))
            }
        }
    }
}

/// Why a ledger fixture step failed.
enum LedgerFixtureFailure: Error, Equatable {
    /// The event is not in the store.
    case unplaced(EventId)
}
