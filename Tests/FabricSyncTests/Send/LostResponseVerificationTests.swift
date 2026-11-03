import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// Requests whose response was lost after the server applied them, settled by reading the server back instead of by
/// trusting a repeat (backbone 4.5, 4.6, BB-A19, C50), on the scripted send server and the harness's manual clock: the
/// retry and the read-back come when the test moves the clock by exactly the bound that schedules them.
///
/// What the server answers is the server's fact, checked once against tuwunel in plain HTTP by FabricInteropTests'
/// `ServerFactsInteropTests` (a repeated kick of a user who already left is refused `M_FORBIDDEN`; `creation_content`'s
/// idempotency key is kept in `m.room.create`).
@Suite(.scratchDirectory)
struct LostResponseVerificationTests {
    /// The user the kick removes.
    static let bob = try! UserId("@bob:example.org")
    /// The first backoff of backbone 4.6 with no jitter, the delay before a lost request is retried or read back.
    static let firstBackoff: Duration = .seconds(2)
    /// How long `sync.membership` waits for the store to show an accepted change before it reads the member event back.
    static let observationDeadline: Duration = .seconds(30)

    /// A kick whose response was lost is repeated after exactly the first backoff; the server refuses the repeat with
    /// `M_FORBIDDEN` because Bob already left, the member event read back states `leave`, so the refusal is the change
    /// already made and the kick waits for the store to show it. At the observation deadline the member event, read back
    /// again, still states `leave`, and the kick counts as done: it succeeds and its row goes, never shown as failed.
    @Test func lostKickIsVerifiedAndCountsAsDoneOnManualTime() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let room = SendHarness.room
        let kick = "POST \(ScriptedSendServer.path(of: Kick(roomId: room, request: KickRequest(userId: Self.bob))))"
        let member = "GET \(ScriptedSendServer.path(of: GetRoomStateWithKey(roomId: room, eventType: try EventType("m.room.member"), stateKey: StateKey(Self.bob.rawValue))))"
        harness.server.script(kick, first: [.lost, .refused(.forbidden, status: 403)])
        harness.server.script(member, first: [.json(#"{"membership":"leave"}"#), .json(#"{"membership":"leave"}"#)])
        let intent = try await harness.submit(MembershipCommand(room: room, action: .kick(Self.bob)))

        // Act
        let run = try await harness.launch(watching: [intent])
        let retryDeadline = harness.time.nextDeadline?.after
        let kicksBeforeTheBackoff = harness.server.requests.filter { $0 == kick }.count
        await harness.time.advance(by: Self.firstBackoff)
        let kicksAfterTheBackoff = harness.server.requests.filter { $0 == kick }.count
        let readsAfterTheRefusal = harness.server.requests.filter { $0 == member }.count
        let outcomeBeforeTheDeadline = run.outcomes
        let verifyDeadline = harness.time.nextDeadline?.after
        await harness.time.advance(by: Self.observationDeadline)
        let outcome = run.outcomes
        await run.stop()
        let row = try await harness.intent(intent)

        // Assert
        #expect(retryDeadline == Self.firstBackoff)
        #expect(kicksBeforeTheBackoff == 1)
        #expect(kicksAfterTheBackoff == 2)
        #expect(readsAfterTheRefusal == 1)
        #expect(outcomeBeforeTheDeadline == [nil])
        #expect(verifyDeadline == Self.observationDeadline)
        #expect(outcome == [.succeeded])
        #expect(row == .noRow)
        #expect(harness.server.requests.filter { $0 == member }.count == 2)
        #expect(Set(harness.server.bodies(of: kick).map { String(decoding: $0, as: UTF8.self) }) == [#"{"user_id":"@bob:example.org"}"#])
    }

    /// BB-A19 (C50): an imported creation is read back before its first post (the server lists no room then), `POST
    /// /createRoom` reaches the server and its response is lost; after exactly the first backoff Fabric reads the joined
    /// rooms back again and the `m.room.create` of each, finds the room whose create event carries the creation's
    /// idempotency key (and not the other joined room, whose key is another's), records it, and once the store shows the
    /// join the creation succeeds naming that room. Only one creation is ever posted.
    @Test func lostRoomCreationIsFoundByItsKeyAndNeverPostedAgain() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let other = try RoomId("!other:example.org")
        let created = try RoomId("!created:example.org")
        let create = "POST \(ScriptedSendServer.path(of: CreateRoom(request: CreateRoomRequest())))"
        let joined = "GET \(ScriptedSendServer.path(of: GetJoinedRooms()))"
        let createType = try EventType("m.room.create")
        let otherCreate = "GET \(ScriptedSendServer.path(of: GetRoomStateWithKey(roomId: other, eventType: createType, stateKey: StateKey(""))))"
        let createdCreate = "GET \(ScriptedSendServer.path(of: GetRoomStateWithKey(roomId: created, eventType: createType, stateKey: StateKey(""))))"
        harness.server.script(create, first: [.lost])
        let intent = try await harness.submit(CreateRoomCommand(request: CreateRoomRequest(name: "Created once")), lane: .independent)

        // Act
        let run = try await harness.launch(watching: [intent])
        let posted = try #require(harness.server.bodies(of: create).first)
        let key = try JSONDocument.parse(posted).root.member("creation_content").decode(String.self, at: "app.fabric.idempotency_key")
        harness.server.script(joined, first: [.json(#"{"joined_rooms":["\#(other.rawValue)","\#(created.rawValue)"]}"#)])
        harness.server.script(otherCreate, first: [.json(#"{"room_version":"11","app.fabric.idempotency_key":"another creation"}"#)])
        harness.server.script(createdCreate, first: [.json(#"{"room_version":"11","app.fabric.idempotency_key":"\#(key)"}"#)])
        let readBackDeadline = harness.time.nextDeadline?.after
        let requestsBeforeTheBackoff = harness.server.requests
        await harness.time.advance(by: Self.firstBackoff)
        let outcomeBeforeTheJoin = run.outcomes
        try await harness.join(created)
        try await run.settle()
        let outcome = run.outcomes
        await run.stop()
        let room = try await harness.read { snapshot throws(StoreFailure) in try RoomCreations.room(of: intent, in: snapshot) }

        // Assert
        #expect(readBackDeadline == Self.firstBackoff)
        #expect(requestsBeforeTheBackoff == [joined, create])
        #expect(outcomeBeforeTheJoin == [nil])
        #expect(outcome == [.succeeded])
        #expect(room == .known(created))
        #expect(harness.server.requests.filter { $0 == create }.count == 1)
        #expect(harness.server.requests.filter { $0 == joined }.count == 2)
        #expect(harness.server.requests.filter { $0 == otherCreate || $0 == createdCreate } == [otherCreate, createdCreate])
    }
}
