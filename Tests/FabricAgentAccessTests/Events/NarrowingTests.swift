import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// Narrowing reaches live consumers without a new request (agent access 4.6, 4.10 "Mid-session"): on a change of agent
/// access a pending `wait_for_events` drops the accounts its client's grant no longer covers, ends with no events when
/// none is left, and never returns gathered events of a conversation hidden meanwhile; a subscription to a URI the grant
/// now hides gets one final `resources/updated` and then no more. (A step the narrowed grant refuses is withdrawn by
/// `StepPlanTests.accessChangeWithdrawsTheRevokedClientsSteps`; a media handle's event is resolved again at each read,
/// in `ProcessAccountSourcesTests.mediaEventsRoomIsResolvedAgainAtEveryRead` over a real store.)
@Suite(.scratchDirectory)
struct NarrowingTests {
    /// The catalog of the probe kinds and resources.
    private static func catalog() throws -> AccessCatalog {
        try AccessCatalog(
            entries: [
                .tool(NameLength.self), .tool(GatedRoomRead.self), .eventKind(ProbeMessage.self), .eventKind(MessagesMissingEvent.self), .resource(ProbeAccountResource.self),
                .resource(ProbeConversationResource.self),
            ])
    }

    /// A wait of the test client for messages on `accounts`.
    private static func wait(_ accounts: [AccessGrant], after: String?, timeout: Duration) -> EventWaitRequest {
        EventWaitRequest(client: AccessWorld.client, connection: 1, accounts: accounts, kinds: ["message"], includeMyOwn: false, after: after, timeout: timeout)
    }

    /// A wait over two accounts keeps waiting when one of them leaves the grant and an arrival comes there, answers the
    /// other account's arrival alone, and a wait whose last account leaves the grant ends at once as `noGrantLeft`
    /// with no events.
    @Test func pendingWaitDropsAnAccountTheGrantNoLongerCoversAndEndsWhenNoneIsLeft() async throws {
        // Arrange
        let world = CommandWorld()
        let journal = MemoryJournal()
        let visibility = MemoryVisibility()
        let hub = world.hub(try Self.catalog(), journal: journal, visibility: visibility)
        let personal = AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)
        let work = AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceWorkKey, scope: .read)
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.topic", room: AccessWorld.room, sender: AccessWorld.bob)
        journal.append(AccessWorld.aliceWorkKey, source: .roomEvent, type: "m.room.topic", room: AccessWorld.room, sender: AccessWorld.bob)
        let start = try await hub.wait(Self.wait([personal, work], after: nil, timeout: .zero))
        let both = world.time.activity.root("test.wait") {
            await EventHubTests.attempt { () throws(ToolError) in try await hub.wait(Self.wait([personal, work], after: start.cursor, timeout: .seconds(50))) }
        }
        await world.time.settle()

        // Act
        visibility.uncover(AccessWorld.aliceWorkKey)
        await hub.accessChanged()
        await world.time.settle()
        journal.append(AccessWorld.aliceWorkKey, source: .roomEvent, type: "m.room.message", room: AccessWorld.room, sender: AccessWorld.bob)
        await hub.journalChanged(AccessWorld.aliceWorkKey)
        await world.time.settle()
        await world.time.advance(by: EventHub.coalescing)
        await world.time.advance(by: EventHub.gather)
        let pendingAfterTheWorkArrival = await hub.pendingCount
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: AccessWorld.room, sender: AccessWorld.bob)
        await hub.journalChanged(AccessWorld.aliceKey)
        await world.time.settle()
        await world.time.advance(by: EventHub.coalescing)
        await world.time.advance(by: EventHub.gather)
        let answered = try await both.value.get()
        let lone = world.time.activity.root("test.wait") {
            await EventHubTests.attempt { () throws(ToolError) in try await hub.wait(Self.wait([personal], after: answered.cursor, timeout: .seconds(50))) }
        }
        await world.time.settle()
        visibility.uncover(AccessWorld.aliceKey)
        await hub.accessChanged()
        await world.time.settle()
        let ended = try await lone.value.get()

        // Assert
        #expect(pendingAfterTheWorkArrival == 1)
        #expect(answered.events.map(\.accountKey) == [AccessWorld.aliceKey])
        #expect(answered.end == .answered)
        #expect(ended.events.isEmpty)
        #expect(ended.end == .noGrantLeft)
        #expect(await hub.pendingCount == 0)
        await world.finish()
    }

    /// An arrival gathered while the wait waits out its gather window is not returned when its conversation is hidden
    /// before the window ends: the wait goes on waiting and answers nothing at its timeout.
    @Test func eventsGatheredInAConversationHiddenMidWaitAreNotReturned() async throws {
        // Arrange
        let world = CommandWorld()
        let journal = MemoryJournal()
        let visibility = MemoryVisibility()
        let hub = world.hub(try Self.catalog(), journal: journal, visibility: visibility)
        let personal = AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)
        let start = try await hub.wait(Self.wait([personal], after: nil, timeout: .zero))
        let waiting = world.time.activity.root("test.wait") {
            await EventHubTests.attempt { () throws(ToolError) in try await hub.wait(Self.wait([personal], after: start.cursor, timeout: .seconds(50))) }
        }
        await world.time.settle()

        // Act
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: AccessWorld.room, sender: AccessWorld.bob)
        await hub.journalChanged(AccessWorld.aliceKey)
        await world.time.settle()
        await world.time.advance(by: EventHub.coalescing)
        visibility.hide(AccessWorld.room)
        await hub.accessChanged()
        await world.time.settle()
        await world.time.advance(by: EventHub.gather)
        let pendingAfterTheGather = await hub.pendingCount
        await world.time.advance(by: .seconds(50))
        let answered = try await waiting.value.get()

        // Assert
        #expect(pendingAfterTheGather == 1)
        #expect(answered.events.isEmpty)
        #expect(answered.end == .answered)
        await world.finish()
    }

    /// A subscription to a conversation the grant now hides gets one final `resources/updated` at the change of
    /// access and none after; the account's conversation list stays subscribed, gets no update for an arrival in the
    /// hidden conversation and one for an arrival in a conversation the grant still shows.
    @Test func subscriptionToAHiddenConversationGetsOneFinalUpdateAndThenNone() async throws {
        // Arrange
        let world = CommandWorld()
        let catalog = try Self.catalog()
        let journal = MemoryJournal()
        let visibility = MemoryVisibility()
        let grant = AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)
        let server = world.server(
            catalog, grants: FixedGrants(standings: ["approved": AccessWorld.approved([grant])]), facts: FixedFacts(accounts: [:], rooms: [:]),
            events: world.hub(catalog, journal: journal, visibility: visibility))
        let conversation = "fabric://account/%40alice%3Aexample.org/conversation/%21design%3Aexample.org"
        let conversations = "fabric://account/%40alice%3Aexample.org/conversations"
        let other = try RoomId("!other:example.org")
        let feed = await server.changes(for: AccessWorld.peer(), interest: ChangeInterest(lists: [], resources: .only([conversation, conversations])))
        let received = ReceivedChanges()
        let consumer = world.time.activity.root("test.feed") {
            for await change in feed {
                received.append(change)
            }
        }

        // Act
        visibility.hide(AccessWorld.room)
        try await server.accessChanged()
        await world.time.advance(by: .zero)
        let atTheChange = received.all
        await world.time.advance(by: .seconds(2))
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: AccessWorld.room, sender: AccessWorld.bob)
        await server.journalChanged(AccessWorld.aliceKey)
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: other, sender: AccessWorld.bob)
        await server.journalChanged(AccessWorld.aliceKey)
        await world.time.advance(by: .seconds(2))
        let later = Array(received.all.dropFirst(atTheChange.count))
        consumer.cancel()
        await consumer.value

        // Assert
        #expect(atTheChange == [.resourceUpdated(uri: conversation)])
        #expect(!later.contains(.resourceUpdated(uri: conversation)))
        #expect(later == [.resourceUpdated(uri: conversations)])
        await world.finish()
    }

    /// The arrival that turns encryption on in a conversation hides it from a grant without encrypted conversations
    /// (4.10 "Mid-session"): a subscription naming it gets one final `resources/updated` at that arrival, and a feed of
    /// every resource (a legacy session, which passes on its own subscriptions' updates) gets the same one; neither gets
    /// another for a later message there or a second `m.room.encryption`, even one flagged as turning it on.
    @Test func conversationTurningEncryptedGetsOneFinalUpdateAndThenNone() async throws {
        // Arrange
        let world = CommandWorld()
        let journal = MemoryJournal()
        let visibility = MemoryVisibility()
        let grant = AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)
        let server = world.server(
            try Self.catalog(), grants: FixedGrants(standings: ["approved": AccessWorld.approved([grant])]), facts: FixedFacts(accounts: [:], rooms: [:]),
            events: world.hub(try Self.catalog(), journal: journal, visibility: visibility))
        let conversation = "fabric://account/%40alice%3Aexample.org/conversation/%21design%3Aexample.org"
        let named = await server.changes(for: AccessWorld.peer(), interest: ChangeInterest(lists: [], resources: .only([conversation])))
        let every = await server.changes(for: AccessWorld.peer(), interest: ChangeInterest(lists: [], resources: .every))
        let (namedSeen, everySeen) = (ReceivedChanges(), ReceivedChanges())
        let consumers = [(named, namedSeen), (every, everySeen)].map { feed, seen in
            world.time.activity.root("test.feed") {
                for await change in feed {
                    seen.append(change)
                }
            }
        }

        // Act
        visibility.hide(AccessWorld.room)
        journal.append(
            AccessWorld.aliceKey, source: .roomEvent, type: "m.room.encryption", room: AccessWorld.room, sender: AccessWorld.bob,
            facts: ArrivalFacts(turnsEncryptionOn: true))
        await server.journalChanged(AccessWorld.aliceKey)
        await world.time.advance(by: .zero)
        let atTheArrival = (namedSeen.all, everySeen.all)
        await world.time.advance(by: .seconds(2))
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: AccessWorld.room, sender: AccessWorld.bob)
        journal.append(
            AccessWorld.aliceKey, source: .roomEvent, type: "m.room.encryption", room: AccessWorld.room, sender: AccessWorld.bob,
            facts: ArrivalFacts(turnsEncryptionOn: true))
        await server.journalChanged(AccessWorld.aliceKey)
        await world.time.advance(by: .seconds(2))
        let later = (namedSeen.all.dropFirst(atTheArrival.0.count), everySeen.all.dropFirst(atTheArrival.1.count))
        for consumer in consumers {
            consumer.cancel()
            await consumer.value
        }

        // Assert
        #expect(atTheArrival.0 == [.resourceUpdated(uri: conversation)])
        #expect(atTheArrival.1 == [.resourceUpdated(uri: conversation)])
        #expect(Array(later.0) == [])
        #expect(Array(later.1) == [])
        await world.finish()
    }

    /// An `m.room.encryption` in a room already encrypted (new settings; it replaced the earlier one, so it turns
    /// nothing on) hides nothing a grant without encrypted conversations showed (4.6, 4.10): neither a subscription
    /// naming the room, which the grant never showed, nor a feed of every resource (a legacy session, whose
    /// subscriptions may name it) gets an update, so a client learns nothing of a room its grant hides.
    @Test func encryptionResentInARoomAlreadyEncryptedSendsNoUpdate() async throws {
        // Arrange
        let world = CommandWorld()
        let journal = MemoryJournal()
        let visibility = MemoryVisibility()
        visibility.hide(AccessWorld.room)
        let grant = AccessWorld.grant(AccessWorld.alice, key: AccessWorld.aliceKey, scope: .read)
        let server = world.server(
            try Self.catalog(), grants: FixedGrants(standings: ["approved": AccessWorld.approved([grant])]), facts: FixedFacts(accounts: [:], rooms: [:]),
            events: world.hub(try Self.catalog(), journal: journal, visibility: visibility))
        let conversation = "fabric://account/%40alice%3Aexample.org/conversation/%21design%3Aexample.org"
        let named = await server.changes(for: AccessWorld.peer(), interest: ChangeInterest(lists: [], resources: .only([conversation])))
        let every = await server.changes(for: AccessWorld.peer(), interest: ChangeInterest(lists: [], resources: .every))
        let (namedSeen, everySeen) = (ReceivedChanges(), ReceivedChanges())
        let consumers = [(named, namedSeen), (every, everySeen)].map { feed, seen in
            world.time.activity.root("test.feed") {
                for await change in feed {
                    seen.append(change)
                }
            }
        }

        // Act
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.encryption", room: AccessWorld.room, sender: AccessWorld.bob)
        journal.append(AccessWorld.aliceKey, source: .roomEvent, type: "m.room.message", room: AccessWorld.room, sender: AccessWorld.bob)
        await server.journalChanged(AccessWorld.aliceKey)
        await world.time.advance(by: .seconds(2))
        let seen = (namedSeen.all, everySeen.all)
        for consumer in consumers {
            consumer.cancel()
            await consumer.value
        }

        // Assert
        #expect(seen.0 == [])
        #expect(seen.1 == [])
        await world.finish()
    }
}
