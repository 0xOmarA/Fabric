import FabricCore
import FabricE2EE
import FabricJSON
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// PN 1.7.6 "Sender's device list pending" beyond live messages: a catch-up message granted an individual present, and
/// a shown placeholder whose key arrives later, wait for their sender's device list while it waits for a query instead
/// of carrying the 1.7.10 sentence for good. A settled list posts the text its authenticity gives; when the 30 s context
/// grace expires first, the sentence is posted (the strict reading). A message whose sender's list is settled is never
/// delayed, and one held message holds back nothing else of its batch.
@Suite(.scratchDirectory)
struct SenderDeviceListHoldTests {
    /// The sender whose list waits for a query.
    static let carol = MessageAuthenticityNotificationTests.carol
    /// The other member, whose list is settled.
    static let dave = try! UserId("@dave:example.org")
    /// The group room of carol, dave and the user.
    static let room = MessageAuthenticityNotificationTests.room
    /// The decrypted text.
    static let secret = MessageAuthenticityNotificationTests.secret
    /// A decrypted message that mentions the user, so its notification sounds.
    static let mention: JSONValue = ["msgtype": "m.text", "body": "are you there?", "m.mentions": ["user_ids": [.string(LedgerFixture.me.rawValue)]]]

    /// The fixture at privacy `full` with the room.
    static func prepared() async throws -> LedgerFixture {
        try await MessageAuthenticityNotificationTests.prepared(privacy: .full)
    }

    /// Commits `deadlines` in one `notify.deadlinesDue` job transaction.
    static func expire(_ deadlines: [LedgerDeadline], in fixture: LedgerFixture) async throws {
        try await fixture.write(.job(NotificationLedger.deadlinesJob, .random())) { txn throws(StoreFailure) in
            try fixture.ledger.deadlinesDue(deadlines, in: &txn)
        }
    }

    /// The deadlines the owner's `LedgerDeadlines` keeps: the store's, and the update graces its ledger holds.
    static func ownerDeadlines(_ fixture: LedgerFixture) async throws -> [LedgerDeadline] {
        let ledger = fixture.ledger
        return try await fixture.read { snapshot throws(StoreFailure) in try ledger.pendingDeadlines(in: snapshot) }
    }

    /// A catch-up message from carol while her list waits for a query is granted its individual present but not posted;
    /// once her list settles with a device of no cross-signing identity, the change of her trust inputs posts it with its
    /// text, silently and as its only notification.
    @Test func catchUpMessageWaitsForTheSenderDeviceList() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        let event = try await fixture.decryptedEvent("$c1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.secret)
        try await fixture.sync(Self.room, [event], origin: LedgerOrigins.catchUp())
        let held = try await fixture.candidate(Self.room, event.id)
        let whileHeld = try await fixture.presentedNotification(of: event.id)
        fixture.authenticity.set(try #require(try await fixture.eventNid(event.id)), .identitylessDevice)
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, false)

        // Act
        try await fixture.trustChanged(of: Self.carol, touching: event.id)
        let shown = try await fixture.shownText()
        let present = try await fixture.presentedNotification(of: event.id)

        // Assert
        #expect(held?.arrival == .catchUp)
        #expect(held?.state == .awaitingContext)
        #expect(whileHeld == nil)
        #expect(try await fixture.candidate(Self.room, event.id)?.state == .shown(.individual))
        #expect(shown == "message: secret plans")
        #expect(present?.request?.sound == NotificationSound.none)
        #expect(try await fixture.presented().filter { $0.row.lane == .messages }.count == 1)
        await fixture.release()
    }

    /// The held catch-up message has a context grace even though carol's list never settles; its expiry posts the
    /// sentence.
    @Test func heldCatchUpMessageTakesTheSentenceWhenTheGraceExpires() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        let event = try await fixture.decryptedEvent("$c1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.secret)
        try await fixture.sync(Self.room, [event], origin: LedgerOrigins.catchUp())
        try await fixture.trustChanged(of: Self.carol, touching: event.id)
        let stillHeld = try await fixture.candidate(Self.room, event.id)?.state
        let graces = try await Self.ownerDeadlines(fixture)

        // Act
        try await Self.expire(graces, in: fixture)
        let shown = try await fixture.shownText()

        // Assert
        #expect(stillHeld == .awaitingContext)
        #expect(graces.count == 1)
        guard case .contextGrace? = graces.first else {
            Issue.record("the held catch-up message has no context grace: \(graces)")
            return
        }
        #expect(try await fixture.candidate(Self.room, event.id)?.state == .shown(.individual))
        #expect(shown == "unverified device")
        await fixture.release()
    }

    /// In one catch-up response, carol's mention waits for her list while dave's earlier mention is posted at once with
    /// the episode's sound, which carol's held present, the newest and so the best of the room, does not take.
    @Test func catchUpBatchIsNotHeldBackByOneSendersList() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        let early = try await fixture.decryptedEvent("$d1", in: Self.room, from: Self.dave, authenticity: .identitylessDevice, content: Self.mention)
        let late = try await fixture.decryptedEvent("$c1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.mention)

        // Act
        try await fixture.sync(Self.room, [early, late], origin: LedgerOrigins.catchUp())
        let daves = try await fixture.presentedNotification(of: early.id)
        let carols = try await fixture.presentedNotification(of: late.id)

        // Assert
        #expect(try await fixture.candidate(Self.room, early.id)?.state == .shown(.individual))
        #expect(try await fixture.candidate(Self.room, late.id)?.state == .awaitingContext)
        #expect(carols == nil)
        #expect(daves?.request?.sound == .standard)
        guard case .message? = daves?.request?.text else {
            Issue.record("dave's mention lost its text: \(String(describing: daves?.request?.text))")
            return
        }
        await fixture.release()
    }

    /// A catch-up message from carol whose list is settled is posted in the response's own transaction, with the
    /// sentence its `notCrossSigned` reading gives.
    @Test func catchUpMessageFromASettledListIsNotDelayed() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        let event = try await fixture.decryptedEvent("$c1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.secret)

        // Act
        try await fixture.sync(Self.room, [event], origin: LedgerOrigins.catchUp())
        let shown = try await fixture.shownText()

        // Assert
        #expect(try await fixture.candidate(Self.room, event.id)?.state == .shown(.individual))
        #expect(shown == "unverified device")
        #expect(try await Self.ownerDeadlines(fixture).isEmpty)
        await fixture.release()
    }

    /// A shown placeholder whose key arrives while carol's list waits for a query keeps the placeholder, and neither a
    /// trust change while the list still waits nor a resolved sender name posts its content; once her list settles with
    /// a device of no cross-signing identity, the update carries the text.
    @Test func placeholderUpdateWaitsForTheSenderDeviceList() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        let event = try await fixture.shownPlaceholder("$p1", in: Self.room, from: Self.carol)
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        fixture.authenticity.set(try #require(try await fixture.eventNid(event)), .notCrossSigned)
        try await fixture.decrypt(Self.room, event, type: "m.room.message", content: Self.secret)
        let held = try await fixture.candidate(Self.room, event)?.state
        let afterKey = try await fixture.shownText()
        try await fixture.trustChanged(of: Self.carol, touching: event)
        try await fixture.resolveLookup(Self.room, of: Self.carol, name: "Carol")
        let whileHeld = try await fixture.shownText()
        let graces = try await Self.ownerDeadlines(fixture)
        fixture.authenticity.set(try #require(try await fixture.eventNid(event)), .identitylessDevice)
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, false)

        // Act
        try await fixture.trustChanged(of: Self.carol, touching: event)
        let shown = try await fixture.shownText()

        // Assert
        #expect(held == .placeholderShown)
        #expect(afterKey == "new message")
        #expect(whileHeld == "new message")
        #expect(graces.count == 1)
        guard case .updateGrace? = graces.first else {
            Issue.record("the held update has no grace: \(graces)")
            return
        }
        #expect(try await fixture.candidate(Self.room, event)?.state == .shown(.individual))
        #expect(shown == "message: secret plans")
        #expect(try await fixture.presented().filter { $0.row.lane == .messages }.count == 1)
        await fixture.release()
    }

    /// The held update's grace expires while carol's list still waits: the update carries the sentence, and the grace
    /// is gone.
    @Test func heldPlaceholderUpdateTakesTheSentenceWhenTheGraceExpires() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        let event = try await fixture.shownPlaceholder("$p1", in: Self.room, from: Self.carol)
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        fixture.authenticity.set(try #require(try await fixture.eventNid(event)), .notCrossSigned)
        try await fixture.decrypt(Self.room, event, type: "m.room.message", content: Self.secret)
        let graces = try await Self.ownerDeadlines(fixture)

        // Act
        try await Self.expire(graces, in: fixture)
        let shown = try await fixture.shownText()

        // Assert
        #expect(graces.count == 1)
        #expect(try await fixture.candidate(Self.room, event)?.state == .shown(.individual))
        #expect(shown == "unverified device")
        #expect(try await Self.ownerDeadlines(fixture).isEmpty)
        await fixture.release()
    }

    /// A placeholder whose key arrives while carol's list is settled is updated in the key's transaction, with the
    /// sentence, and no grace is held for it.
    @Test func placeholderUpdateFromASettledListIsNotDelayed() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        let event = try await fixture.shownPlaceholder("$p1", in: Self.room, from: Self.carol)
        fixture.authenticity.set(try #require(try await fixture.eventNid(event)), .notCrossSigned)

        // Act
        try await fixture.decrypt(Self.room, event, type: "m.room.message", content: Self.secret)
        let shown = try await fixture.shownText()

        // Assert
        #expect(try await fixture.candidate(Self.room, event)?.state == .shown(.individual))
        #expect(shown == "unverified device")
        #expect(try await Self.ownerDeadlines(fixture).isEmpty)
        await fixture.release()
    }

    /// A new owner takes over the update a previous owner held: it finds the decrypted placeholder in the store (and not
    /// the placeholder whose key never came), restarts its grace, and the grace's expiry posts the update.
    @Test func newOwnerTakesOverAHeldPlaceholderUpdate() async throws {
        // Arrange
        let previous = try await Self.prepared()
        let event = try await previous.shownPlaceholder("$p1", in: Self.room, from: Self.carol)
        _ = try await previous.shownPlaceholder("$p2", in: Self.room, from: Self.dave)
        previous.authenticity.setListAwaitingQuery(of: Self.carol, true)
        previous.authenticity.set(try #require(try await previous.eventNid(event)), .notCrossSigned)
        try await previous.decrypt(Self.room, event, type: "m.room.message", content: Self.secret)
        let owner = try await previous.reopened()
        let before = try await Self.ownerDeadlines(owner)

        // Act
        let ledger = owner.ledger
        try await owner.read { snapshot throws(StoreFailure) in try ledger.adoptHeldUpdates(in: snapshot) }
        let adopted = try await Self.ownerDeadlines(owner)
        try await Self.expire(adopted, in: owner)
        let texts = try await owner.presented().compactMap(\.request?.text)

        // Assert
        #expect(before.isEmpty)
        #expect(adopted == [.updateGrace(room: try #require(try await owner.roomNid(Self.room)), event: try #require(try await owner.eventNid(event)))])
        #expect(try await owner.candidate(Self.room, event)?.state == .shown(.individual))
        #expect(texts.contains { if case .messageFromUnverifiedDevice = $0 { true } else { false } })
        #expect(texts.contains { if case .newMessage = $0 { true } else { false } })
        await owner.release()
    }
}

/// The decrypted catch-up messages and shown placeholders of the hold tests.
extension LedgerFixture {
    /// An encrypted event `id` of `sender` two hours old, so a catch-up response classifies it as catch-up, interned and
    /// already decrypted to `content` with `authenticity`, as EI decrypts it in the transaction that places it.
    func decryptedEvent(
        _ id: String, in room: RoomId, from sender: UserId, authenticity value: MessageAuthenticity, content: JSONValue
    ) async throws -> TestEvent {
        let event = try EventId(id)
        let nid = try await write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.intern(event, receivedIn: try txn.intern(room)).nid
        }
        plaintext.decrypt(nid, type: "m.room.message", content: content)
        authenticity.set(nid, value)
        return .encrypted(id, from: sender, age: 2 * 60 * 60 * 1_000)
    }

    /// Places encrypted `id` of `sender` live and lets its decryption grace expire, so its placeholder is shown.
    func shownPlaceholder(_ id: String, in room: RoomId, from sender: UserId) async throws -> EventId {
        let event = try EventId(id)
        try await sync(room, [.encrypted(id, from: sender)], origin: LedgerOrigins.live())
        guard let nid = try await eventNid(event), let roomNid = try await roomNid(room) else {
            throw LedgerFixtureError.missingEvent
        }
        try await write(.job(NotificationLedger.deadlinesJob, .random())) { txn throws(StoreFailure) in
            try self.ledger.deadlinesDue([.decryptionGrace(room: roomNid, event: nid)], in: &txn)
        }
        return event
    }

    /// The message-lane notification of `event`, if any.
    func presentedNotification(of event: EventId) async throws -> PresentedNotification? {
        let nid = try await eventNid(event)
        return try await presented().first { row in
            guard row.row.lane == .messages, case .event(_, let found)? = try? row.row.identifier.parts.subject else {
                return false
            }
            return found == nid
        }
    }
}
