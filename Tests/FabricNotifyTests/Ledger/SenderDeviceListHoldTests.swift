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
/// delayed, and one held message holds back nothing else of its batch. A held catch-up grant keeps what its ranking
/// gave it: its place in its room's allowance and, when granted, the episode's one sound.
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

    /// Sets the rules with `.m.rule.encrypted` off (`LateCatchUpDecryptionTests.mentionsOnlyEncrypted`), so an
    /// undecryptable group message waits silently for its key.
    static func mentionsOnlyEncrypted(_ fixture: LedgerFixture) async throws {
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(
                TestRulesWrite.global, LateCatchUpDecryptionTests.mentionsOnlyEncrypted.encoded(), effect: .changes([.pushRules: [.account]]))
        }
    }

    /// The deadlines the owner's `LedgerDeadlines` keeps: the store's, and the update graces its ledger holds.
    static func ownerDeadlines(_ fixture: LedgerFixture) async throws -> [LedgerDeadline] {
        let ledger = fixture.ledger
        return try await fixture.read { snapshot throws(StoreFailure) in try ledger.pendingDeadlines(in: snapshot) }
    }

    /// A catch-up message from carol while her list waits for a query is granted its individual present but not posted;
    /// once her list settles with a device of no cross-signing identity, the change of her trust inputs posts it with its
    /// text, as its only notification.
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
        #expect(present != nil)
        #expect(try await fixture.presented().filter { $0.row.lane == .messages }.count == 1)
        await fixture.release()
    }

    /// The held catch-up mention has a context grace even though carol's list never settles; its expiry posts the
    /// sentence, with the episode's sound the ranking gave it.
    @Test func heldCatchUpMessageTakesTheSentenceWhenTheGraceExpires() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        let event = try await fixture.decryptedEvent("$c1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.mention)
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
        #expect(shown == "message: are you there?")
        #expect(try await fixture.presentedNotification(of: event.id)?.request?.sound == .standard)
        await fixture.release()
    }

    /// In one catch-up response, carol's mention waits for her list while dave's earlier mention is posted at once. The
    /// ranking is the one it would be without the wait: carol's mention, the newest and so the best of the room, takes
    /// the episode's sound, so dave's is silent and carol's sounds when her settled list posts it.
    @Test func catchUpBatchIsNotHeldBackByOneSendersList() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        let early = try await fixture.decryptedEvent("$d1", in: Self.room, from: Self.dave, authenticity: .identitylessDevice, content: Self.mention)
        let late = try await fixture.decryptedEvent("$c1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.mention)

        // Act
        try await fixture.sync(Self.room, [early, late], origin: LedgerOrigins.catchUp())
        let daves = try await fixture.presentedNotification(of: early.id)
        let carolsWhileHeld = try await fixture.presentedNotification(of: late.id)
        let carolsState = try await fixture.candidate(Self.room, late.id)?.state
        fixture.authenticity.set(try #require(try await fixture.eventNid(late.id)), .identitylessDevice)
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, false)
        try await fixture.trustChanged(of: Self.carol, touching: late.id)
        let carols = try await fixture.presentedNotification(of: late.id)

        // Assert
        #expect(try await fixture.candidate(Self.room, early.id)?.state == .shown(.individual))
        #expect(carolsState == .awaitingContext)
        #expect(carolsWhileHeld == nil)
        #expect(daves?.request?.sound == NotificationSound.none)
        guard case .message? = daves?.request?.text else {
            Issue.record("dave's mention lost its text: \(String(describing: daves?.request?.text))")
            return
        }
        #expect(carols?.request?.sound == .standard)
        guard case .message? = carols?.request?.text else {
            Issue.record("carol's mention lost its text: \(String(describing: carols?.request?.text))")
            return
        }
        await fixture.release()
    }

    /// carol's held mention took the episode's sound, but the transaction that settles her list also posts dave's live
    /// mention, which sounds: carol's is posted silently beside it, so the transaction sounds once.
    @Test func heldGrantYieldsItsSoundToALivePresentOfItsTransaction() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        let held = try await fixture.decryptedEvent("$c1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.mention)
        try await fixture.sync(Self.room, [held], origin: LedgerOrigins.catchUp())
        let carolsNid = try #require(try await fixture.eventNid(held.id))
        fixture.authenticity.set(carolsNid, .identitylessDevice)
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, false)
        let live = TestEvent.text("$d2", from: Self.dave, "hello", mentions: [LedgerFixture.me])

        // Act
        try await fixture.sync(Self.room, [live], origin: LedgerOrigins.live(since: "s2")) { txn throws(StoreFailure) in
            try txn.execute(TestEventWrite.touch, carolsNid, effect: .changes([.trust: [.user(Self.carol)]]))
        }
        let carols = try await fixture.presentedNotification(of: held.id)
        let daves = try await fixture.presentedNotification(of: live.id)

        // Assert
        #expect(try await fixture.candidate(Self.room, held.id)?.state == .shown(.individual))
        #expect(daves?.request?.sound == .standard)
        #expect(carols?.request?.sound == NotificationSound.none)
        await fixture.release()
    }

    /// In one catch-up response, carol's older mention waits for her list while dave's newer mention, the best of the
    /// room, takes the episode's sound and is posted at once: carol's held grant was not given the sound, so it is
    /// posted silently when her list settles, and the catch-up sounds once.
    @Test func heldGrantThatWasNotGivenTheSoundIsPostedSilently() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        let early = try await fixture.decryptedEvent("$c1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.mention)
        let late = try await fixture.decryptedEvent("$d1", in: Self.room, from: Self.dave, authenticity: .identitylessDevice, content: Self.mention)
        try await fixture.sync(Self.room, [early, late], origin: LedgerOrigins.catchUp())
        let carolsState = try await fixture.candidate(Self.room, early.id)?.state
        let daves = try await fixture.presentedNotification(of: late.id)
        fixture.authenticity.set(try #require(try await fixture.eventNid(early.id)), .identitylessDevice)
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, false)

        // Act
        try await fixture.trustChanged(of: Self.carol, touching: early.id)
        let carols = try await fixture.presentedNotification(of: early.id)

        // Assert
        #expect(carolsState == .awaitingContext)
        #expect(daves?.request?.sound == .standard)
        #expect(try await fixture.candidate(Self.room, early.id)?.state == .shown(.individual))
        #expect(carols != nil)
        #expect(carols?.request?.sound == NotificationSound.none)
        await fixture.release()
    }

    /// Under mentions-only rules for encrypted groups, a limited catch-up response ranks dave's decrypted mention, which
    /// takes the episode's sound, while carol's message waits for its key; its key then arrives while carol's list waits,
    /// so her mention takes a late-highlight slot without the spent sound and is held. Released by her settled list, it
    /// is posted silently.
    @Test func heldLateHighlightWithoutTheSoundIsPostedSilently() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        try await Self.mentionsOnlyEncrypted(fixture)
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        let daves = try await fixture.decryptedEvent("$d1", in: Self.room, from: Self.dave, authenticity: .identitylessDevice, content: Self.mention)
        let event = try EventId("$late")
        try await fixture.sync(
            Self.room, [.encrypted("$late", from: Self.carol, age: 2 * 60 * 60 * 1_000), daves], limited: true, origin: LedgerOrigins.catchUp())
        let davesPresent = try await fixture.presentedNotification(of: daves.id)
        fixture.authenticity.set(try #require(try await fixture.eventNid(event)), .notCrossSigned)
        try await fixture.decrypt(Self.room, event, type: "m.room.message", content: Self.mention)
        let held = try await fixture.candidate(Self.room, event)?.state
        let episodes = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.episodes(in: snapshot) }
        fixture.authenticity.set(try #require(try await fixture.eventNid(event)), .identitylessDevice)
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, false)

        // Act
        try await fixture.trustChanged(of: Self.carol, touching: event)
        let carols = try await fixture.presentedNotification(of: event)

        // Assert
        #expect(davesPresent?.request?.sound == .standard)
        #expect(held == .awaitingContext)
        #expect(episodes.map(\.individualUsed) == [2])
        #expect(try await fixture.candidate(Self.room, event)?.state == .shown(.individual))
        #expect(carols?.request?.relevance == .highlight)
        #expect(carols?.request?.sound == NotificationSound.none)
        await fixture.release()
    }

    /// Two catch-up episodes each hold one mention of carol's with its episode's sound; one settled list releases both
    /// in one transaction, which sounds once: one of them sounds and the other is posted silently.
    @Test func heldGrantsReleasedTogetherSoundOnce() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        let first = try await fixture.decryptedEvent("$c1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.mention)
        try await fixture.sync(Self.room, [first], origin: LedgerOrigins.catchUp(since: "s1"))
        let second = try await fixture.decryptedEvent("$c2", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.mention)
        try await fixture.sync(Self.room, [second], origin: LedgerOrigins.catchUp(since: "s2"))
        let held = [try await fixture.candidate(Self.room, first.id)?.state, try await fixture.candidate(Self.room, second.id)?.state]
        for event in [first, second] {
            fixture.authenticity.set(try #require(try await fixture.eventNid(event.id)), .identitylessDevice)
        }
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, false)

        // Act
        try await fixture.trustChanged(of: Self.carol, touching: first.id)
        let presents = [try await fixture.presentedNotification(of: first.id), try await fixture.presentedNotification(of: second.id)]

        // Assert
        #expect(held == [.awaitingContext, .awaitingContext])
        #expect(presents.compactMap(\.self).count == 2)
        #expect(presents.filter { $0?.request?.sound == .standard }.count == 1)
        #expect(presents.filter { $0?.request?.sound == NotificationSound.none }.count == 1)
        await fixture.release()
    }

    /// carol's held mention took its episode's sound, but the sync segment whose trust mark settles her list also ranks
    /// a new catch-up episode, whose sound goes to dave's mention: carol's is posted silently beside it, so the
    /// transaction sounds once.
    @Test func heldGrantYieldsItsSoundToACatchUpPresentOfItsTransaction() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        let held = try await fixture.decryptedEvent("$c1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.mention)
        try await fixture.sync(Self.room, [held], origin: LedgerOrigins.catchUp(since: "s1"))
        let carolsNid = try #require(try await fixture.eventNid(held.id))
        fixture.authenticity.set(carolsNid, .identitylessDevice)
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, false)
        let daves = try await fixture.decryptedEvent("$d2", in: Self.room, from: Self.dave, authenticity: .identitylessDevice, content: Self.mention)

        // Act
        try await fixture.sync(Self.room, [daves], origin: LedgerOrigins.catchUp(since: "s2")) { txn throws(StoreFailure) in
            try txn.execute(TestEventWrite.touch, carolsNid, effect: .changes([.trust: [.user(Self.carol)]]))
        }
        let carols = try await fixture.presentedNotification(of: held.id)
        let davesPresent = try await fixture.presentedNotification(of: daves.id)

        // Assert
        #expect(try await fixture.candidate(Self.room, held.id)?.state == .shown(.individual))
        #expect(try await fixture.candidate(Self.room, daves.id)?.state == .shown(.individual))
        #expect(davesPresent?.request?.sound == .standard)
        #expect(carols != nil)
        #expect(carols?.request?.sound == NotificationSound.none)
        await fixture.release()
    }

    /// The ranking reads the senders' device lists only for the candidates it grants an individual present: of carol's
    /// eight catch-up messages, three take the room's individual slots and five join its summary, and her list is read
    /// three times.
    @Test func rankingReadsTheSenderListOnlyForIndividualGrants() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        var events: [TestEvent] = []
        for index in 0..<8 {
            events.append(try await fixture.decryptedEvent("$c\(index)", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.secret))
        }
        let before = fixture.authenticity.listReads

        // Act
        try await fixture.sync(Self.room, events, origin: LedgerOrigins.catchUp())
        let reads = fixture.authenticity.listReads - before

        // Assert
        let states = try await fixture.candidates(Self.room).map(\.state)
        #expect(states.filter { $0 == .shown(.individual) }.count == 3)
        #expect(states.filter { $0 == .summarised }.count == 5)
        #expect(reads == 3)
        await fixture.release()
    }

    /// carol's three mentions, held for her list, spend the room's allowance of 3 individual presents in the episode
    /// (PN 1.7.5): dave's mention, whose key arrives while the episode is still open, joins the room's summary instead of
    /// taking a fourth, and once carol's list settles the room has exactly 3 individual presents.
    @Test func heldCatchUpGrantsCountAgainstTheRoomAllowance() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        try await Self.mentionsOnlyEncrypted(fixture)
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        var events: [TestEvent] = [.encrypted("$d1", from: Self.dave, age: 2 * 60 * 60 * 1_000)]
        for index in 0..<3 {
            events.append(
                try await fixture.decryptedEvent("$c\(index)", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.mention))
        }
        try await fixture.sync(Self.room, events, limited: true, origin: LedgerOrigins.catchUp())
        let held = try await fixture.candidates(Self.room).filter { $0.state == .awaitingContext }.count

        // Act
        try await fixture.decrypt(Self.room, try EventId("$d1"), type: "m.room.message", content: Self.mention)
        let daves = try await fixture.candidate(Self.room, try EventId("$d1"))
        for index in 0..<3 {
            fixture.authenticity.set(try #require(try await fixture.eventNid(try EventId("$c\(index)"))), .identitylessDevice)
        }
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, false)
        try await fixture.trustChanged(of: Self.carol, touching: try EventId("$c0"))
        let individual = try await fixture.candidates(Self.room).filter { $0.state == .shown(.individual) }.count

        // Assert
        #expect(held == 3)
        #expect(daves?.state == .summarised)
        #expect(try await fixture.presentedNotification(of: try EventId("$d1")) == nil)
        #expect(individual == 3)
        await fixture.release()
    }

    /// A new owner posts a previous owner's held mention when its restarted grace expires, silently: no owner remembers
    /// the ranking that gave it the episode's sound (CR-W7-12).
    @Test func newOwnerPostsAPreviousOwnersHeldGrantSilently() async throws {
        // Arrange
        let previous = try await Self.prepared()
        previous.authenticity.setListAwaitingQuery(of: Self.carol, true)
        let event = try await previous.decryptedEvent("$c1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.mention)
        try await previous.sync(Self.room, [event], origin: LedgerOrigins.catchUp())
        let owner = try await previous.reopened()
        let graces = try await Self.ownerDeadlines(owner)

        // Act
        try await Self.expire(graces, in: owner)
        let present = try await owner.presentedNotification(of: event.id)

        // Assert
        #expect(graces.count == 1)
        #expect(try await owner.candidate(Self.room, event.id)?.state == .shown(.individual))
        #expect(present != nil)
        #expect(present?.request?.sound == NotificationSound.none)
        await owner.release()
    }

    /// Under mentions-only rules for encrypted groups (`mentionsOnlyEncrypted`), a limited
    /// catch-up response places carol's two-hour-old message undecryptable, so it waits silently for its key while its
    /// episode stays open for the gap; its key then arrives while carol's list waits for a query, decrypting it to a
    /// mention with `notCrossSigned`. Returns the event.
    static func heldLateHighlight(_ fixture: LedgerFixture) async throws -> EventId {
        try await mentionsOnlyEncrypted(fixture)
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        let event = try EventId("$late")
        try await fixture.sync(Self.room, [.encrypted("$late", from: Self.carol, age: 2 * 60 * 60 * 1_000)], limited: true, origin: LedgerOrigins.catchUp())
        #expect(try await fixture.candidate(Self.room, event)?.state == .awaitingDecryption)
        fixture.authenticity.set(try #require(try await fixture.eventNid(event)), .notCrossSigned)
        try await fixture.decrypt(Self.room, event, type: "m.room.message", content: Self.mention)
        return event
    }

    /// A catch-up mention whose key arrives after its response was ranked takes its individual slot in the open episode
    /// (the late-highlight rule), but its present waits for carol's list; once her list settles with a device of no
    /// cross-signing identity, it is posted with its text and the episode's sound the slot gave it.
    @Test func lateHighlightWaitsForTheSenderDeviceList() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        let event = try await Self.heldLateHighlight(fixture)
        let held = try await fixture.candidate(Self.room, event)?.state
        let whileHeld = try await fixture.presentedNotification(of: event)
        let episodes = try await fixture.read { snapshot throws(StoreFailure) in try LedgerInspection.episodes(in: snapshot) }
        fixture.authenticity.set(try #require(try await fixture.eventNid(event)), .identitylessDevice)
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, false)

        // Act
        try await fixture.trustChanged(of: Self.carol, touching: event)
        let shown = try await fixture.shownText()
        let present = try await fixture.presentedNotification(of: event)

        // Assert
        #expect(held == .awaitingContext)
        #expect(whileHeld == nil)
        #expect(episodes.map(\.individualUsed) == [1])
        #expect(try await fixture.candidate(Self.room, event)?.state == .shown(.individual))
        #expect(shown == "message: are you there?")
        #expect(present?.request?.relevance == .highlight)
        #expect(present?.request?.sound == .standard)
        #expect(try await fixture.presented().filter { $0.row.lane == .messages }.count == 1)
        await fixture.release()
    }

    /// The held late highlight has a context grace though carol's list never settles; its expiry posts the sentence.
    @Test func heldLateHighlightTakesTheSentenceWhenTheGraceExpires() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        let event = try await Self.heldLateHighlight(fixture)
        try await fixture.trustChanged(of: Self.carol, touching: event)
        let stillHeld = try await fixture.candidate(Self.room, event)?.state
        let graces = try await Self.ownerDeadlines(fixture)

        // Act
        try await Self.expire(graces, in: fixture)
        let shown = try await fixture.shownText()

        // Assert
        #expect(stillHeld == .awaitingContext)
        #expect(graces == [.contextGrace(room: try #require(try await fixture.roomNid(Self.room)), event: try #require(try await fixture.eventNid(event)))])
        #expect(try await fixture.candidate(Self.room, event)?.state == .shown(.individual))
        #expect(shown == "message: are you there?")
        #expect(try await fixture.presentedNotification(of: event)?.request?.sound == .standard)
        await fixture.release()
    }

    /// A membership change in the room (a lazy-loaded member's lookup resolving, common during a sign-in catch-up)
    /// re-evaluates every candidate waiting for context, carol's held message among them: while her list still waits,
    /// it stays held and nothing is posted.
    @Test func heldCatchUpMessageStaysHeldThroughAMembershipChange() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        let event = try await fixture.decryptedEvent("$c1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.secret)
        try await fixture.sync(Self.room, [event], origin: LedgerOrigins.catchUp())

        // Act
        try await fixture.resolveLookup(Self.room, of: Self.carol, name: "Carol")

        // Assert
        #expect(try await fixture.candidate(Self.room, event.id)?.state == .awaitingContext)
        #expect(try await fixture.presentedNotification(of: event.id) == nil)
        #expect(try await Self.ownerDeadlines(fixture).count == 1)
        await fixture.release()
    }

    /// A change of the room's state re-evaluates carol's held message as a membership change does: it stays held.
    @Test func heldCatchUpMessageStaysHeldThroughARoomStateChange() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        let event = try await fixture.decryptedEvent("$c1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.secret)
        try await fixture.sync(Self.room, [event], origin: LedgerOrigins.catchUp())
        let nid = try #require(try await fixture.eventNid(event.id))

        // Act
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(TestEventWrite.touch, nid, effect: .changes([.roomState: [.room(Self.room)]]))
        }

        // Assert
        #expect(try await fixture.candidate(Self.room, event.id)?.state == .awaitingContext)
        #expect(try await fixture.presentedNotification(of: event.id) == nil)
        await fixture.release()
    }

    /// Decryption marks in the room while carol's list waits leave her held message held: another event's decryption,
    /// and her own message's (a better session for it, say), which re-evaluates it.
    @Test func heldCatchUpMessageStaysHeldThroughDecryptionMarks() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        let event = try await fixture.decryptedEvent("$c1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.secret)
        try await fixture.sync(Self.room, [event], origin: LedgerOrigins.catchUp())
        try await fixture.sync(Self.room, [.encrypted("$d1", from: Self.dave)], origin: LedgerOrigins.live(since: "s2"))
        fixture.authenticity.set(try #require(try await fixture.eventNid(try EventId("$d1"))), .identitylessDevice)

        // Act
        try await fixture.decrypt(Self.room, try EventId("$d1"), type: "m.room.message", content: Self.secret)
        let afterOther = try await fixture.candidate(Self.room, event.id)?.state
        try await fixture.decrypt(Self.room, event.id, type: "m.room.message", content: Self.secret)

        // Assert
        #expect(afterOther == .awaitingContext)
        #expect(try await fixture.candidate(Self.room, event.id)?.state == .awaitingContext)
        #expect(try await fixture.presentedNotification(of: event.id) == nil)
        await fixture.release()
    }

    /// "Notifications on this Mac" switched off while carol's message is held: once her list settles, the held grant
    /// is suppressed rather than posted.
    @Test func heldCatchUpMessageIsSuppressedWhenDeliveryWasSwitchedOff() async throws {
        // Arrange
        let fixture = try await Self.prepared()
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, true)
        let event = try await fixture.decryptedEvent("$c1", in: Self.room, from: Self.carol, authenticity: .notCrossSigned, content: Self.secret)
        try await fixture.sync(Self.room, [event], origin: LedgerOrigins.catchUp())
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try LedgerPreferences.setDeviceDelivery(.off, in: &txn)
        }
        fixture.authenticity.set(try #require(try await fixture.eventNid(event.id)), .identitylessDevice)
        fixture.authenticity.setListAwaitingQuery(of: Self.carol, false)

        // Act
        try await fixture.trustChanged(of: Self.carol, touching: event.id)

        // Assert
        #expect(try await fixture.candidate(Self.room, event.id)?.state == .suppressed(.deviceDeliveryOff))
        #expect(try await fixture.presentedNotification(of: event.id) == nil)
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
        #expect(shown == "message: secret plans")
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
        #expect(shown == "message: secret plans")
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
        #expect(shown == "message: secret plans")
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
        #expect(texts.contains { if case .message(_, _, .text(let body)) = $0 { body == UserText("secret plans") } else { false } })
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
