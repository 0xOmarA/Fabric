import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// A first message to someone new, written offline (DESIGN 3.12.3; the fourth audit's A-grade finding): the chat it
/// creates, with its invitation, waits under the person's hour like any message. After an hour without a connection the
/// creation is held, and neither the chat is created, nor the person invited, nor the message sent when the network
/// returns; one second short of the hour it goes, and the first message keeps the hour of the person's act.
@Suite(.serialized, .scratchDirectory)
struct HeldNewChatTests {
    /// The person written to.
    static let bob = try! UserId("@bob:example.org")
    /// The room the server creates.
    static let created = try! RoomId("!new-chat:example.org")

    /// Offline for an hour: the creation is held; when the path returns, no room is created and nothing is sent.
    @Test func aNewChatWrittenOfflineIsHeldAfterAnHour() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        harness.server.createRooms(as: Self.created)
        let (creation, _) = try await Self.open(in: harness)
        let run = try await PathRun.start(harness)

        // Act
        await harness.time.advance(by: .seconds(3_600))
        try await run.settle()
        let held = try await harness.intent(creation)
        try await run.online()
        await harness.time.advance(by: .seconds(61))
        try await run.settle()
        await run.stop()

        // Assert
        #expect(held.isHeld)
        #expect(harness.server.roomCreations == 0)
        #expect(harness.server.puts.isEmpty)
    }

    /// A held new chat is listed for the conversation list's top with the person written to and the first message's text,
    /// and a waiting one is not: the list shows only what the person must decide on. Sign Out's count of unsent messages
    /// includes its first message, waiting and held.
    @Test func aHeldNewChatIsListedWithItsPersonAndText() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let (creation, _) = try await Self.open(in: harness)
        let run = try await PathRun.start(harness)

        // Act
        await harness.time.advance(by: .seconds(3_599))
        try await run.settle()
        let waiting = try await harness.read { snapshot throws(StoreFailure) in try HeldConversations.all(in: snapshot) }
        let unsentWhileWaiting = try await Self.unsent(harness)
        await harness.time.advance(by: .seconds(1))
        try await run.settle()
        let held = try await harness.read { snapshot throws(StoreFailure) in try HeldConversations.all(in: snapshot) }
        await run.stop()

        let unsent = try await Self.unsent(harness)

        // Assert
        #expect(waiting.isEmpty)
        #expect(held == [HeldConversation(intent: creation, people: [Self.bob], body: "hello Bob")])
        #expect(unsentWhileWaiting == 1)
        #expect(unsent == 1)
    }

    /// A room the Create Room form made offline with no first message, held after an hour, is listed by its name for the
    /// list's top (with Create Now and Delete); Sign Out counts nothing for it, since it carries no message.
    @Test func aHeldRoomWithoutAMessageIsListedByItsName() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let creation = try await harness.submit(CreateRoomCommand(request: CreateRoomRequest(name: "Design")), lane: .independent)
        let run = try await PathRun.start(harness)

        // Act
        await harness.time.advance(by: .seconds(3_600))
        try await run.settle()
        let held = try await harness.read { snapshot throws(StoreFailure) in try HeldConversations.all(in: snapshot) }
        let unsent = try await Self.unsent(harness)
        await run.stop()

        // Assert
        #expect(held == [HeldConversation(intent: creation, people: [], body: nil, room: "Design")])
        #expect(unsent == 0)
    }

    /// One second short of the hour: the chat is created when the path returns, and its first message is queued with the
    /// instant of the person's act, not the creation's moment; Sign Out counts it once, from the creation or its row.
    @Test func aNewChatOneSecondShortOfTheHourIsCreatedAndItsMessageKeepsTheHour() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        harness.server.createRooms(as: Self.created)
        let (creation, message) = try await Self.open(in: harness)
        let run = try await PathRun.start(harness)

        // Act
        await harness.time.advance(by: .seconds(3_599))
        try await run.settle()
        try await run.online()
        let instants = try await harness.read { snapshot throws(StoreFailure) -> [Int64?] in
            [creation, IntentID(message.send)].map { id in try? snapshot.query(BoundSinceProbe.byID, id.bytes).first }
        }
        let unsent = try await Self.unsent(harness)
        let sent = harness.server.puts.count
        await run.stop()

        // Assert
        #expect(harness.server.roomCreations == 1)
        #expect(unsent == (sent == 0 ? 1 : 0), "the first message, now in the room's queue, counts once until it is sent")
        #expect(instants == [MacClock.reference.milliseconds, MacClock.reference.milliseconds])
    }

    /// Sign Out's count of what has not reached the server.
    static func unsent(_ harness: SendHarness) async throws -> Int {
        try await OutgoingRepository(readers: harness.readers, submissions: OutgoingSubmissions(), inbox: .none).unsentCount()
    }

    /// Submits Bob's new chat with its first message, as New Message does, and imports it.
    static func open(in harness: SendHarness) async throws -> (IntentID, FirstMessage) {
        let message = FirstMessage(transaction: .generate(), send: .random(), content: SendHarness.content("hello Bob"))
        let id = try await harness.submit(OpenDMCommand(user: bob, firstMessage: message), lane: .independent)
        return (id, message)
    }
}
