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

/// A room act made offline (audit row 14, DESIGN 3.12.3): an invitation, a room setting or a room document edit still
/// unsent an hour after the person made it, without a connection, is held and never done by itself; Try Again does it
/// once, Delete never; one short of the hour is done when the network returns. Its conversation reads it as a held act,
/// and a message the person sends after it waits behind it. The real kinds run on the harness's manual clocks.
@Suite(.serialized, .scratchDirectory)
struct HeldRoomActTests {
    /// Each act, offline for an hour: held, listed for its conversation, and no request of it when the path returns.
    @Test(arguments: RoomAct.allCases)
    func aRoomActThatWaitedAnHourIsHeldAndNeverDoneByItself(_ act: RoomAct) async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let intent = try await act.submit(to: harness)
        let run = try await PathRun.start(harness)

        // Act
        await harness.time.advance(by: .seconds(3_600))
        try await run.settle()
        let held = try await harness.intent(intent)
        try await run.online()
        await harness.time.advance(by: .seconds(600))
        try await run.settle()
        let listed = try await harness.read { snapshot throws(StoreFailure) in try HeldActs.inRoom(SendHarness.room, in: snapshot) }
        let rows = try await OutgoingRepository(readers: harness.readers, submissions: OutgoingSubmissions(), inbox: .none).items(in: SendHarness.room)
        await run.stop()

        // Assert
        #expect(held.isHeld)
        #expect(act.requests(harness) == 0)
        #expect(listed.map(\.intent) == [intent])
        #expect(listed.first?.act == act.expected)
        #expect(listed.first?.standing == .stillPossible)
        #expect(listed.first?.reach == .nothingLeft)
        #expect(rows.compactMap(\.heldAct).map(\.intent) == [intent])
    }

    /// One second short of the hour: the act is done once when the path returns.
    @Test(arguments: RoomAct.allCases)
    func aRoomActOneSecondShortOfTheHourIsDone(_ act: RoomAct) async throws {
        // Arrange
        let harness = try await SendHarness.make()
        _ = try await act.submit(to: harness)
        let run = try await PathRun.start(harness)

        // Act
        await harness.time.advance(by: .seconds(3_599))
        try await run.settle()
        try await run.online()
        await run.stop()

        // Assert
        #expect(act.requests(harness) == 1)
    }

    /// Try Again on a held invitation, online: it is sent once.
    @Test func tryAgainDoesAHeldActOnce() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let invite = try await RoomAct.invite.submit(to: harness)
        let run = try await PathRun.start(harness)
        await harness.time.advance(by: .seconds(3_600))
        try await run.settle()
        try await run.online()
        let before = RoomAct.invite.requests(harness)
        let control = IntentControl(kinds: harness.kinds)

        // Act
        try await harness.write { txn throws(StoreFailure) in
            _ = try control.reopen(invite, in: &txn)
        }
        try await run.settle()
        let after = RoomAct.invite.requests(harness)
        await run.stop()

        // Assert
        #expect(before == 0)
        #expect(after == 1)
    }

    /// Delete on a held topic change: it is gone, and nothing reaches the server when the path returns.
    @Test func deleteOfAHeldActDoesItNever() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let topic = try await RoomAct.topic.submit(to: harness)
        let run = try await PathRun.start(harness)
        await harness.time.advance(by: .seconds(3_600))
        try await run.settle()
        let control = IntentControl(kinds: harness.kinds)

        // Act
        try await harness.write { txn throws(StoreFailure) in
            _ = try control.dismiss(topic, in: &txn)
        }
        try await run.online()
        await harness.time.advance(by: .seconds(61))
        try await run.settle()
        let after = try await harness.intent(topic)
        await run.stop()

        // Assert
        #expect(after.isGone)
        #expect(RoomAct.topic.requests(harness) == 0)
    }

    /// A message the person sends while an invitation they made offline is held waits behind it in the room's order, its
    /// row saying it waits for the change before it.
    @Test func aMessageAfterAHeldActWaitsBehindIt() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        _ = try await RoomAct.invite.submit(to: harness)
        let run = try await PathRun.start(harness)
        await harness.time.advance(by: .seconds(3_600))
        try await run.settle()
        try await run.online()

        // Act
        let message = try await HeldAct.message.submit(to: harness)
        try await run.settle()
        let rows = try await OutgoingRepository(readers: harness.readers, submissions: OutgoingSubmissions(), inbox: .none).items(in: SendHarness.room)
        await run.stop()

        // Assert
        #expect(rows.first { $0.transaction == message.transaction }?.queue == .behindHeld(.act))
        #expect(HeldAct.message.reached(harness, message) == 0)
    }

    /// The order of a room's queue (the lead's finding of 2026-11-16): a message the server refused, then a rename. The
    /// rename does not overtake the message, which the queue keeps first; it is listed for its conversation as waiting
    /// behind a message not sent, and its row says so, while the server has no rename. Delete of the failed message lets
    /// it go: the server gets the rename once, and nothing waits any more.
    @Test func aRenameBehindAFailedMessageWaitsShownAndGoesOnceTheMessageIsDeleted() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        harness.server.refuse(1, with: .forbidden, status: 403)
        let run = try await PathRun.start(harness, path: .satisfied)
        let message = try await HeldAct.message.submit(to: harness)
        try await run.settle()
        let rename = try await harness.submit(
            SetStateCommand(room: SendHarness.room, eventType: try EventType("m.room.name"), stateKey: StateKey(""), content: ["name": "Renamed"]))
        try await run.settle()

        // Act
        let waiting = try await harness.read { snapshot throws(StoreFailure) in try HeldActs.inRoom(SendHarness.room, in: snapshot) }
        let rows = try await OutgoingRepository(readers: harness.readers, submissions: OutgoingSubmissions(), inbox: .none).items(in: SendHarness.room)
        let writesWhileWaiting = harness.server.stateWrites.count
        _ = try await harness.submit(CancelOutgoingCommand(room: SendHarness.room, item: message.transaction))
        try await run.settle()
        let after = try await harness.read { snapshot throws(StoreFailure) in try HeldActs.inRoom(SendHarness.room, in: snapshot) }
        let writes = harness.server.stateWrites.count
        await run.stop()

        // Assert
        #expect(waiting.map(\.intent) == [rename])
        #expect(waiting.first?.wait == .behind(.message))
        #expect(waiting.first?.act == .setting(try EventType("m.room.name")))
        #expect(rows.first { $0.heldAct?.intent == rename }?.queue == .behindHeld(.message))
        #expect(writesWhileWaiting == 0)
        #expect(writes == 1)
        #expect(after.isEmpty)
    }

    /// A room's state documents are the person's act in the room and held after an hour; their private account data and
    /// push rules are not.
    @Test func onlyARoomsStateDocumentsAreHeld() throws {
        // Arrange
        let state = LaneKey.sharedDocument(.state(SendHarness.room, try EventType("m.room.pinned_events"), StateKey("")))
        let tags = LaneKey.sharedDocument(.roomTags(SendHarness.room))
        let global = LaneKey.sharedDocument(.globalAccountData(try EventType("m.direct")))

        // Act
        let bounds = [state, tags, global].map { SharedDocumentEditKind<UserDocuments>.connectivityBound(onKey: $0) }
        let identity = SharedDocumentEditKind<IdentityDocuments>.connectivityBound(onKey: state)

        // Assert
        #expect(bounds == [ConnectivityBounds.personsAct, nil, nil])
        #expect(identity == nil)
    }
}

/// One room act the person makes offline, and what the server received of it.
enum RoomAct: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// An invitation.
    case invite
    /// A topic change.
    case topic
    /// Turning encryption on, which runs on no lane (`SetStateKind.lane(for:)`): its conversation is told by its room.
    case encryption

    /// The person invited.
    static let invitee = try! UserId("@ava:example.org")

    /// The name in the test's arguments.
    var testDescription: String { rawValue }

    /// The act as its conversation lists it.
    var expected: HeldActKind {
        switch self {
        case .invite: .invite(Self.invitee)
        case .topic: .setting(try! EventType("m.room.topic"))
        case .encryption: .setting(try! EventType("m.room.encryption"))
        }
    }

    /// Submits the act as the window does and imports it; returns its intent.
    func submit(to harness: SendHarness) async throws -> IntentID {
        switch self {
        case .invite:
            return try await harness.submit(MembershipCommand(room: SendHarness.room, action: .invite(Self.invitee)))
        case .topic:
            return try await harness.submit(
                SetStateCommand(room: SendHarness.room, eventType: try EventType("m.room.topic"), stateKey: StateKey(""), content: ["topic": "offline"]))
        case .encryption:
            return try await harness.submit(try EncryptionTurnedOnHereTests.turnOn(), lane: .independent)
        }
    }

    /// How many requests of the act the server received.
    func requests(_ harness: SendHarness) -> Int {
        switch self {
        case .invite: harness.server.requests.filter { $0.hasPrefix("POST ") && $0.hasSuffix("/invite") }.count
        case .topic, .encryption: harness.server.stateWrites.count
        }
    }
}
