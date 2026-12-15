import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// A message into a room the account created encrypted, or was invited to encrypted, never leaves in clear, whatever
/// order sync shows the room in (DC 9.4, 12.4; 2026-11-15). A server writes a new room one event at a time, the
/// creator's join before the `initial_state` events and the invitations after them; a sync answered in between shows the
/// account joined to a room with neither `m.room.encryption` nor the invitee, and read as a complete snapshot that
/// confirmed the room unencrypted, so the first message queued with the creation went out as `m.room.message`. Every
/// test here forces that order: the creation's join arrives in a complete snapshot without the encryption event or the
/// invitee, and only later the rest. The message must wait, never `PUT` in clear, and be planned encrypted once the rest
/// arrives (this harness composes no key sharing, so an encrypted send stops at its key shares here; the system suite's
/// `MessagePersonToolTests` reads the encrypted event at a real server).
@Suite(.scratchDirectory)
struct EncryptedCreationOrderTests {
    /// The person the chats are with.
    static let carol = try! UserId("@carol:example.org")
    /// The room the server creates.
    static let chat = try! RoomId("!created:example.org")

    /// A brand-new chat has no possible lost response to reconcile, even on an account with other rooms.
    @Test(arguments: [false, true])
    func aFreshCreationDoesNotInspectEveryJoinedRoom(direct: Bool) async throws {
        // Arrange
        let harness = try await Self.harness()
        let joined = "GET " + ScriptedSendServer.path(of: GetJoinedRooms())
        harness.server.script(joined, first: [.json(#"{"joined_rooms":["!other:example.org"]}"#)])
        if direct {
            _ = try await harness.submit(OpenDMCommand(user: Self.carol, firstMessage: Self.message()), lane: .independent)
        } else {
            _ = try await harness.submit(CreateRoomCommand(request: CreateRoomRequest(name: "Notes")), lane: .independent)
        }

        // Act
        _ = try await harness.importer.importPending()
        try await harness.settle()

        // Assert
        #expect(!harness.server.requests.contains(joined))
        #expect(!harness.server.requests.contains { $0.contains("/state/m.room.create") })
        #expect(harness.server.roomCreations == 1)
    }

    /// The agent tool's `message_person` and the owner's draft to a person with no chat both submit `OpenDMCommand` with
    /// the first message: sync shows the chat mid-creation, and nothing goes out; the rest of the creation arrives, and
    /// the message is planned encrypted.
    @Test func directChatFirstMessageWaitsForTheWholeCreationThenIsPlannedEncrypted() async throws {
        // Arrange
        let harness = try await Self.harness()
        let first = try Self.message()
        _ = try await harness.submit(OpenDMCommand(user: Self.carol, firstMessage: first), lane: .independent)
        _ = try await harness.importer.importPending()
        try await harness.settle()

        // Act
        try await harness.join(Self.chat, state: try Self.midCreation())
        try await harness.settle()
        let midway = try await harness.outgoing(first.transaction)
        let putsMidway = harness.server.puts
        let stepsMidway = try await Self.sendSteps(harness)
        try await harness.join(Self.chat, state: try Self.created())
        try await harness.settle()

        // Assert
        #expect(putsMidway.isEmpty, "nothing leaves while the creation is in progress")
        guard case .found(let row) = midway else {
            Issue.record("the first message is not queued")
            return
        }
        #expect(row.phase == .waiting(.encryptionKnown))
        #expect(stepsMidway == ["awaitPrerequisites"])
        #expect(harness.server.puts.isEmpty, "nothing leaves in clear once the creation is complete either")
        #expect(try await Self.isPlannedEncrypted(harness), "the message is planned encrypted, its key shared with carol")
    }

    /// New Group or Room with a first message (`CreateRoomCommand`): the same order, the same result.
    @Test func newRoomFirstMessageWaitsForTheWholeCreationThenIsPlannedEncrypted() async throws {
        // Arrange
        let harness = try await Self.harness()
        let first = try Self.message()
        let request = CreateRoomRequest(
            name: "Plans", invite: [Self.carol],
            initialState: [
                CreateRoomRequestInitialState(
                    type: "m.room.encryption", stateKey: "", content: JSONObject(members: [JSONObject.Member(key: "algorithm", value: "m.megolm.v1.aes-sha2")]))
            ], preset: .privateChat)
        _ = try await harness.submit(CreateRoomCommand(request: request, firstMessage: first), lane: .independent)
        _ = try await harness.importer.importPending()
        try await harness.settle()

        // Act
        try await harness.join(Self.chat, state: try Self.midCreation())
        try await harness.settle()
        let putsMidway = harness.server.puts
        try await harness.join(Self.chat, state: try Self.created())
        try await harness.settle()

        // Assert
        #expect(putsMidway.isEmpty)
        #expect(harness.server.puts.isEmpty)
        #expect(try await Self.isPlannedEncrypted(harness))
    }

    /// The in-room verification request into a direct chat created for it (EI 1.24): the same order, and the request
    /// is planned only encrypted.
    @Test func verificationRequestIntoANewChatWaitsForTheWholeCreationThenIsPlannedEncrypted() async throws {
        // Arrange
        let harness = try await Self.harness()
        let creator = IntentCreator(kinds: harness.kinds)
        let content = JSONObject(members: [
            JSONObject.Member(key: "msgtype", value: "m.key.verification.request"), JSONObject.Member(key: "body", value: "verify"),
            JSONObject.Member(key: "from_device", value: "SENDDEVICE"), JSONObject.Member(key: "methods", value: ["m.sas.v1"]),
            JSONObject.Member(key: "to", value: .string(Self.carol.rawValue)),
        ])
        let payload = RoomCreationPayload(request: OpenDMKind.request(with: Self.carol), purpose: .verificationRequest(to: Self.carol, content: content))
        let id = IntentID.random()
        try await harness.write { txn throws(StoreFailure) in
            _ = try creator.insert(
                NewIntent<OpenDMKind>(
                    id: id, payload: payload, key: IdempotencyKey(kind: OpenDMKind.id, natural: id.bytes), source: .internalWork, dependencies: [],
                    trace: TraceID.random()),
                in: &txn)
        }
        try await harness.settle()

        // Act
        try await harness.join(Self.chat, state: try Self.midCreation())
        try await harness.settle()
        let putsMidway = harness.server.puts
        try await harness.join(Self.chat, state: try Self.created())
        try await harness.settle()

        // Assert
        #expect(putsMidway.isEmpty)
        #expect(harness.server.puts.isEmpty)
        #expect(try await Self.isPlannedEncrypted(harness), "the request is planned encrypted once the creation is complete")
    }

    /// The app quits after the creation was recorded and before any sync: the record is in the store, so the engine of
    /// the next launch, meeting the mid-creation sync first, still waits, and the message is planned encrypted.
    @Test func aQuitBetweenTheCreationAndTheFirstSyncKeepsTheMessageWaitingAndEncrypted() async throws {
        // Arrange
        let harness = try await Self.harness()
        let first = try Self.message()
        _ = try await harness.submit(OpenDMCommand(user: Self.carol, firstMessage: first), lane: .independent)
        _ = try await harness.importer.importPending()
        let beforeQuit = try await harness.launch()
        await beforeQuit.stop()

        // Act
        try await harness.join(Self.chat, state: try Self.midCreation())
        let relaunched = try await harness.launch()
        let putsMidway = harness.server.puts
        try await harness.join(Self.chat, state: try Self.created())
        try await relaunched.settle()
        await relaunched.stop()

        // Assert
        #expect(putsMidway.isEmpty)
        #expect(harness.server.puts.isEmpty)
        #expect(try await Self.isPlannedEncrypted(harness))
    }

    /// An invitation whose stripped state says the room is encrypted, accepted and answered at once: the join's snapshot
    /// lacks the encryption event and the state endpoint answers 404 (a server that left it out), and the answer waits
    /// instead of leaving in clear.
    @Test func anInvitationSeenEncryptedIsAnsweredOnlyEncrypted() async throws {
        // Arrange
        let harness = try await Self.harness()
        let room = try RoomId("!invited:example.org")
        try await harness.invite(
            room,
            stripped: [
                #"{"type":"m.room.encryption","state_key":"","sender":"@carol:example.org","content":{"algorithm":"m.megolm.v1.aes-sha2"}}"#,
                #"{"type":"m.room.member","state_key":"\#(SendHarness.me.rawValue)","sender":"@carol:example.org","content":{"membership":"invite"}}"#,
            ])
        try await harness.join(room, state: try Self.midCreation(of: room))
        let read = "GET \(ScriptedSendServer.path(of: GetRoomStateWithKey(roomId: room, eventType: try EventType("m.room.encryption"), stateKey: StateKey(""), format: .event)))"
        harness.server.script(read, first: [.refused(.notFound, status: 404), .refused(.notFound, status: 404)])
        let send = try Self.text("on my way", in: room)
        try await harness.submit(send)

        // Act
        try await harness.settle()
        let waiting = try await harness.outgoing(send.transaction)

        // Assert
        #expect(harness.server.puts.isEmpty)
        guard case .found(let row) = waiting else {
            Issue.record("the answer is not queued")
            return
        }
        #expect(row.phase == .waiting(.encryptionKnown))
    }

    /// A room seen encrypted, then a complete snapshot from a server that left the encryption event out: the room stays
    /// encrypted here (the downgrade is recorded, never applied) and a message into it is encrypted.
    @Test func aSnapshotWithoutTheEncryptionEventAfterItWasSeenNeverMakesTheRoomPlaintext() async throws {
        // Arrange
        let harness = try await Self.harness()
        let room = try RoomId("!seen:example.org")
        try await harness.join(room, state: try Self.created(of: room))
        try await harness.join(room, state: try Self.midCreation(of: room) + [try Self.invitee(of: room)])
        let encryption = try await harness.read { snapshot throws(StoreFailure) in try RoomFacts(account: SendHarness.me).encryption(of: room, in: snapshot) }

        // Act
        try await harness.submit(try Self.text("still private", in: room))
        try await harness.settle()

        // Assert
        guard case .encrypted(_, let downgrade) = encryption else {
            Issue.record("the room is no longer encrypted: \(encryption)")
            return
        }
        #expect(downgrade == .encryptionStateMissingOrInvalid)
        #expect(harness.server.puts.isEmpty)
        #expect(try await Self.isPlannedEncrypted(harness))
    }

    /// The state never comes: the first message waits as long as an encrypted send waits for its server, in time
    /// online, then shows not sent because the server did not answer; nothing ever leaves in clear.
    @Test func aCreationThatNeverCompletesEndsNotSentAndNeverInClear() async throws {
        // Arrange
        let harness = try await Self.harness()
        let first = try Self.message()
        _ = try await harness.submit(OpenDMCommand(user: Self.carol, firstMessage: first), lane: .independent)
        _ = try await harness.importer.importPending()
        try await harness.settle()
        try await harness.join(Self.chat, state: try Self.midCreation())
        let run = try await harness.launch()

        // Act
        var waited = Duration.zero
        while waited <= ShareBounds.answerBound + SendReadiness.prerequisiteBound {
            await harness.time.advance(by: SendReadiness.prerequisiteBound)
            waited += SendReadiness.prerequisiteBound
            try await run.settle()
        }
        await run.stop()
        let ended = try await harness.outgoing(first.transaction)

        // Assert
        #expect(harness.server.puts.isEmpty)
        guard case .found(let row) = ended else {
            Issue.record("the first message is gone")
            return
        }
        #expect(row.phase == .failed(.serverNotAnswering))
    }

    /// The steps of the harness's room sends, oldest first.
    static func sendSteps(_ harness: SendHarness) async throws -> [String] {
        try await harness.read { snapshot throws(StoreFailure) in try snapshot.query(RoomSendStepsProbe.all, NoBindings()) }
    }

    /// Whether every room send of the harness is planned encrypted: past its prerequisites, on the steps only an
    /// encrypted send takes (this harness composes no key sharing, so an encrypted send stops at `prepareShares`).
    static func isPlannedEncrypted(_ harness: SendHarness) async throws -> Bool {
        let steps = try await sendSteps(harness)
        return !steps.isEmpty && steps.allSatisfy { ["prepareShares", "encrypt"].contains($0) }
    }

    /// A harness with an Olm account, whose server creates `chat`.
    static func harness() async throws -> SendHarness {
        let harness = try await SendHarness.make(binding: .bound)
        try await harness.createOlmAccount()
        harness.server.createRooms(as: chat)
        return harness
    }

    /// A text message into `room`.
    static func text(_ body: String, in room: RoomId) throws -> SendRoomEventCommand {
        SendRoomEventCommand(room: room, transaction: .generate(), eventType: try EventType("m.room.message"), content: SendHarness.content(body))
    }

    /// A first message.
    static func message() throws -> FirstMessage {
        FirstMessage(transaction: try TransactionId("first"), send: .random(), content: SendHarness.content("hello carol"))
    }

    /// The state a sync shows while the server is still creating `room`: the create event, the account's join and the
    /// preset's events, no `m.room.encryption` and no invitation.
    static func midCreation(of room: RoomId = chat) throws -> [Decoded<TimelineEvent>] {
        let me = SendHarness.me.rawValue
        return try [
            RoomEvents.state("m.room.create", "", #"{"room_version":"11"}"#, id: "$create-\(room.rawValue)", in: room),
            RoomEvents.state("m.room.member", me, #"{"membership":"join"}"#, id: "$me-\(room.rawValue)", in: room),
            RoomEvents.state("m.room.power_levels", "", #"{"users":{"\#(me)":100}}"#, id: "$power-\(room.rawValue)", in: room),
            RoomEvents.state("m.room.join_rules", "", #"{"join_rule":"invite"}"#, id: "$rules-\(room.rawValue)", in: room),
            RoomEvents.state("m.room.history_visibility", "", #"{"history_visibility":"shared"}"#, id: "$visibility-\(room.rawValue)", in: room),
        ]
    }

    /// The state of `room` once its creation finished: the encryption event and carol's invitation added.
    static func created(of room: RoomId = chat) throws -> [Decoded<TimelineEvent>] {
        try midCreation(of: room) + [
            RoomEvents.state("m.room.encryption", "", #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, id: "$encryption-\(room.rawValue)", in: room),
            try invitee(of: room),
        ]
    }

    /// Carol's invitation to `room`.
    static func invitee(of room: RoomId) throws -> Decoded<TimelineEvent> {
        try RoomEvents.state("m.room.member", carol.rawValue, #"{"membership":"invite"}"#, id: "$carol-\(room.rawValue)", in: room)
    }
}

/// The steps of the room sends, oldest first.
private enum RoomSendStepsProbe: StoreQuery {
    /// All of them.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// The step.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT step FROM intent WHERE kind = 'sync.sendRoomEvent' ORDER BY created_commit, rowid" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
