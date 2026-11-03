import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// PN 1.7.6 with CR-W7-12: a decryption grace that expires presents its placeholder with the envelope's sound only
/// for the owner that saw the event arrive; a new owner, which inherits the candidate without an arrival instant and
/// treats its grace as expired at once, presents the placeholder silently, as it would a late key (PN-S9).
@Suite(.scratchDirectory)
struct InheritedGraceTests {
    /// The other member of the direct room.
    static let alice = try! UserId("@alice:example.org")
    /// A direct encrypted room.
    static let room = try! RoomId("!dm:example.org")

    /// The grace expiries the store holds, as a new owner's `LedgerDeadlines` adopts them.
    static func pendingGraces(_ fixture: LedgerFixture) async throws -> [LedgerDeadline] {
        try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.pendingDeadlines(in: snapshot) }
    }

    /// Commits `deadlines` in one `notify.deadlinesDue` job transaction.
    static func expire(_ deadlines: [LedgerDeadline], in fixture: LedgerFixture) async throws {
        try await fixture.write(.job(NotificationLedger.deadlinesJob, .random())) { txn throws(StoreFailure) in
            try fixture.ledger.deadlinesDue(deadlines, in: &txn)
        }
    }

    /// The clear text the held DM decrypts to: with the joined member count unknown, `.m.rule.room_one_to_one`
    /// (sound) and `.m.rule.message` (no sound) cannot be told apart, so the evaluation is undetermined.
    static let hello: JSONValue = ["msgtype": "m.text", "body": "hello"]

    /// The present of the held DM, which is the only present of these tests.
    static func onlyPresent(_ fixture: LedgerFixture) async throws -> PresentedNotification? {
        let presented = try await fixture.presented()
        return presented.count == 1 ? presented.first : nil
    }

    /// The direct room with its joined member count unknown, and the held DM placed live by `fixture`.
    static func heldWithUnknownCount(_ fixture: LedgerFixture, receivedAt: ContinuousClock.Instant? = nil) async throws {
        try await fixture.createRoom(Self.room, members: [Self.alice])
        try await fixture.unknownMemberCount(Self.room)
        try await fixture.sync(Self.room, [.encrypted("$held", from: Self.alice)], origin: LedgerOrigins.live(), receivedAt: receivedAt)
    }

    /// An inherited candidate whose key reaches the new owner before its first deadline, with its push context still
    /// missing, waits for the restarted context grace; the grace expiry presents the provisional decision silently,
    /// since the key's re-evaluation gives the candidate no arrival of its own (CR-W7-12).
    @Test func inheritedCandidateWhoseKeyNeedsContextPresentsSilentlyAtTheContextGrace() async throws {
        // Arrange
        let previous = try await LedgerFixture.make()
        try await Self.heldWithUnknownCount(previous)
        let owner = try await previous.reopened()
        try await owner.decrypt(Self.room, try EventId("$held"), type: "m.room.message", content: Self.hello)
        let waiting = try await owner.candidate(Self.room, try EventId("$held"))
        let graces = try await Self.pendingGraces(owner)

        // Act
        try await Self.expire(graces, in: owner)
        let candidate = try await owner.candidate(Self.room, try EventId("$held"))
        let present = try await Self.onlyPresent(owner)

        // Assert
        #expect(waiting?.state == .awaitingContext)
        #expect(graces.count == 1)
        #expect(candidate?.state == .shown(.individual))
        #expect(present?.request?.category == .message)
        #expect(present?.request?.sound == NotificationSound.none)
        await owner.release()
    }

    /// The same inherited candidate whose context arrives before the restarted grace ends: the late decision is
    /// presented silently.
    @Test func inheritedCandidateWhoseKeyNeedsContextPresentsSilentlyWhenTheContextArrives() async throws {
        // Arrange
        let previous = try await LedgerFixture.make()
        try await Self.heldWithUnknownCount(previous)
        let owner = try await previous.reopened()
        try await owner.decrypt(Self.room, try EventId("$held"), type: "m.room.message", content: Self.hello)
        let waiting = try await owner.candidate(Self.room, try EventId("$held"))

        // Act
        try await owner.partialMembers(Self.room, joined: 2)
        let candidate = try await owner.candidate(Self.room, try EventId("$held"))
        let present = try await Self.onlyPresent(owner)

        // Assert
        #expect(waiting?.state == .awaitingContext)
        #expect(candidate?.state == .shown(.individual))
        #expect(present?.request?.category == .message)
        #expect(present?.request?.sound == NotificationSound.none)
        await owner.release()
    }

    /// A key within the grace (PN 1.7.6): the owner that saw the DM arrive presents the clear message as live, with
    /// `.m.rule.room_one_to_one`'s sound. The DM arrives at t0 and its key at t0 + 2 s.
    @Test func ownerThatSawTheArrivalSoundsForAKeyWithinTheGrace() async throws {
        // Arrange
        let owner = try await LedgerFixture.make()
        let arrival = owner.instants.now
        try await owner.createRoom(Self.room, members: [Self.alice])
        try await owner.sync(Self.room, [.encrypted("$held", from: Self.alice)], origin: LedgerOrigins.live(), receivedAt: arrival)

        // Act
        try await owner.decrypt(Self.room, try EventId("$held"), type: "m.room.message", content: Self.hello, at: arrival.advanced(by: .seconds(2)))
        let candidate = try await owner.candidate(Self.room, try EventId("$held"))
        let present = try await Self.onlyPresent(owner)

        // Assert
        #expect(candidate?.state == .shown(.individual))
        #expect(present?.request?.category == .message)
        #expect(present?.request?.sound == .standard)
        await owner.release()
    }

    /// The same key reaching a new owner that inherited the candidate: the message is presented silently.
    @Test func newOwnerPresentsAnInheritedCandidatesKeySilently() async throws {
        // Arrange
        let previous = try await LedgerFixture.make()
        try await previous.createRoom(Self.room, members: [Self.alice])
        try await previous.sync(Self.room, [.encrypted("$held", from: Self.alice)], origin: LedgerOrigins.live())
        let owner = try await previous.reopened()

        // Act
        try await owner.decrypt(Self.room, try EventId("$held"), type: "m.room.message", content: Self.hello)
        let candidate = try await owner.candidate(Self.room, try EventId("$held"))
        let present = try await Self.onlyPresent(owner)

        // Assert
        #expect(candidate?.state == .shown(.individual))
        #expect(present?.request?.category == .message)
        #expect(present?.request?.sound == NotificationSound.none)
        await owner.release()
    }

    /// The owner that saw the DM arrive, whose key needs context, presents the late decision with
    /// `.m.rule.room_one_to_one`'s sound when the context arrives soon after: the DM at t0, its key at t0 + 2 s, the
    /// context at t0 + 5 s.
    @Test func ownerThatSawTheArrivalSoundsWhenTheContextArrives() async throws {
        // Arrange
        let owner = try await LedgerFixture.make()
        let arrival = owner.instants.now
        try await Self.heldWithUnknownCount(owner, receivedAt: arrival)
        try await owner.decrypt(Self.room, try EventId("$held"), type: "m.room.message", content: Self.hello, at: arrival.advanced(by: .seconds(2)))
        let waiting = try await owner.candidate(Self.room, try EventId("$held"))
        owner.instants.advance(by: .seconds(5))

        // Act
        try await owner.partialMembers(Self.room, joined: 2)
        let candidate = try await owner.candidate(Self.room, try EventId("$held"))
        let present = try await Self.onlyPresent(owner)

        // Assert
        #expect(waiting?.state == .awaitingContext)
        #expect(candidate?.state == .shown(.individual))
        #expect(present?.request?.sound == .standard)
        await owner.release()
    }

    /// A key that needs context keeps the arrival the owner saw: a DM that arrived at t0, whose key comes at
    /// t0 + 31 min and whose context then arrives at t0 + 31 min + 1 s, is past the late-sound window and is presented
    /// silently (the key's transaction does not restart the window).
    @Test func keyNeedingContextKeepsTheOriginalArrival() async throws {
        // Arrange
        let owner = try await LedgerFixture.make()
        let arrival = owner.instants.now
        try await Self.heldWithUnknownCount(owner, receivedAt: arrival)
        try await owner.decrypt(Self.room, try EventId("$held"), type: "m.room.message", content: Self.hello, at: arrival.advanced(by: .seconds(31 * 60)))
        let waiting = try await owner.candidate(Self.room, try EventId("$held"))
        owner.instants.advance(by: .seconds(31 * 60 + 1))

        // Act
        try await owner.partialMembers(Self.room, joined: 2)
        let candidate = try await owner.candidate(Self.room, try EventId("$held"))
        let present = try await Self.onlyPresent(owner)

        // Assert
        #expect(waiting?.state == .awaitingContext)
        #expect(candidate?.state == .shown(.individual))
        #expect(present?.request?.sound == NotificationSound.none)
        await owner.release()
    }

    /// The two sides of the late-sound window (PN 1.7.6: a late decision of a live candidate sounds only while less
    /// than 30 minutes passed since the arrival its owner saw).
    enum LateSoundBoundary: CaseIterable, Sendable {
        /// 29 min 59 s after the arrival: inside the window.
        case lastSecondInside
        /// 30 min after the arrival: the first instant outside it.
        case firstInstantOutside

        /// How long after the arrival the late transaction commits.
        var elapsed: Duration {
            switch self {
            case .lastSecondInside: .seconds(29 * 60 + 59)
            case .firstInstantOutside: .seconds(30 * 60)
            }
        }

        /// The sound the late present must carry.
        var sound: NotificationSound {
            switch self {
            case .lastSecondInside: .standard
            case .firstInstantOutside: .none
            }
        }
    }

    /// A key that comes `boundary.elapsed` after the DM's arrival, with no grace expiry in between, presents the
    /// clear message with `.m.rule.room_one_to_one`'s sound at 29:59 and silently at 30:00.
    @Test(arguments: LateSoundBoundary.allCases)
    func lateKeySoundsOnlyInsideThirtyMinutesOfTheArrival(_ boundary: LateSoundBoundary) async throws {
        // Arrange
        let owner = try await LedgerFixture.make()
        let arrival = owner.instants.now
        try await owner.createRoom(Self.room, members: [Self.alice])
        try await owner.sync(Self.room, [.encrypted("$held", from: Self.alice)], origin: LedgerOrigins.live(), receivedAt: arrival)

        // Act
        try await owner.decrypt(Self.room, try EventId("$held"), type: "m.room.message", content: Self.hello, at: arrival.advanced(by: boundary.elapsed))
        let candidate = try await owner.candidate(Self.room, try EventId("$held"))
        let present = try await Self.onlyPresent(owner)

        // Assert
        #expect(candidate?.state == .shown(.individual))
        #expect(present?.request?.category == .message)
        #expect(present?.request?.sound == boundary.sound)
        await owner.release()
    }

    /// A key that needs context, at t0 + 2 s, whose context comes `boundary.elapsed` after the DM's arrival at t0:
    /// the late decision sounds at 29:59 and is silent at 30:00.
    @Test(arguments: LateSoundBoundary.allCases)
    func lateContextSoundsOnlyInsideThirtyMinutesOfTheArrival(_ boundary: LateSoundBoundary) async throws {
        // Arrange
        let owner = try await LedgerFixture.make()
        let arrival = owner.instants.now
        try await Self.heldWithUnknownCount(owner, receivedAt: arrival)
        try await owner.decrypt(Self.room, try EventId("$held"), type: "m.room.message", content: Self.hello, at: arrival.advanced(by: .seconds(2)))
        owner.instants.advance(by: boundary.elapsed)

        // Act
        try await owner.partialMembers(Self.room, joined: 2)
        let candidate = try await owner.candidate(Self.room, try EventId("$held"))
        let present = try await Self.onlyPresent(owner)

        // Assert
        #expect(candidate?.state == .shown(.individual))
        #expect(present?.request?.sound == boundary.sound)
        await owner.release()
    }

    /// An undecryptable live DM placed by the previous owner: the new owner's first deadline transaction presents the
    /// placeholder, silently.
    @Test func newOwnerPresentsAnInheritedPlaceholderSilently() async throws {
        // Arrange
        let previous = try await LedgerFixture.make()
        try await previous.createRoom(Self.room, members: [Self.alice])
        try await previous.sync(Self.room, [.encrypted("$held", from: Self.alice)], origin: LedgerOrigins.live())
        let owner = try await previous.reopened()
        let inherited = try await Self.pendingGraces(owner)

        // Act
        try await Self.expire(inherited, in: owner)
        let candidate = try await owner.candidate(Self.room, try EventId("$held"))
        let presented = try await owner.presented()

        // Assert
        #expect(inherited.count == 1)
        #expect(candidate?.state == .placeholderShown)
        #expect(presented.count == 1)
        #expect(presented.first?.request?.category == .placeholder)
        #expect(presented.first?.request?.sound == NotificationSound.none)
        await owner.release()
    }

    /// The same DM placed by this owner: its grace expiry presents the placeholder with the envelope's sound
    /// (`.m.rule.encrypted_room_one_to_one`).
    @Test func ownerThatSawTheArrivalPresentsThePlaceholderWithItsSound() async throws {
        // Arrange
        let owner = try await LedgerFixture.make()
        try await owner.createRoom(Self.room, members: [Self.alice])
        try await owner.sync(Self.room, [.encrypted("$held", from: Self.alice)], origin: LedgerOrigins.live())
        let graces = try await Self.pendingGraces(owner)

        // Act
        try await Self.expire(graces, in: owner)
        let candidate = try await owner.candidate(Self.room, try EventId("$held"))
        let presented = try await owner.presented()

        // Assert
        #expect(graces.count == 1)
        #expect(candidate?.state == .placeholderShown)
        #expect(presented.count == 1)
        #expect(presented.first?.request?.category == .placeholder)
        #expect(presented.first?.request?.sound == .standard)
        await owner.release()
    }
}
