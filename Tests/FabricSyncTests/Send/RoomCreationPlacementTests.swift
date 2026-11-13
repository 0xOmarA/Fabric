import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// A room created inside a space is placed there by its own creation intent (W12.2, R058 item 3, CR-W12-98): the
/// command names the space, the stored creation keeps it, and the `settle` step that records the room queues the
/// space's `m.space.child` in the same transaction, so a quit or a form that stopped waiting cannot lose the placement.
@Suite(.scratchDirectory)
struct RoomCreationPlacementTests {
    /// The space the room is created in.
    static let space = try! RoomId("!space:example.org")
    /// The room the server created.
    static let created = try! RoomId("!created:example.org")

    /// The stored creation of `intent`, answered with `room` as the `create` step records it: the payload a resumed
    /// engine runs `settle` with after the app quit between the two steps.
    static func answered(_ intent: IntentID, with room: RoomId, _ harness: SendHarness) async throws -> RoomCreationPayload {
        let stored = try await harness.read { snapshot throws(StoreFailure) in try IntentRecords.payload(of: intent, as: CreateRoomKind.self, in: snapshot) }
        guard case .found(let payload) = stored, case .object(var object) = payload.jsonValue() else {
            throw PlacementTestFailure.creationNotStored
        }
        object["room"] = room.jsonValue()
        return try RoomCreationPayload(json: try JSONDocument.parse(JSONValue.object(object).encoded()).root)
    }

    /// The shared-document edits queued in the harness's store, oldest first.
    static func edits(_ harness: SendHarness) async throws -> [SharedDocumentEdit] {
        try await harness.read { snapshot throws(StoreFailure) -> [SharedDocumentEdit] in
            var edits: [SharedDocumentEdit] = []
            for bytes in try snapshot.query(PlacementIntentsOfKind.byKind, Parameters(SharedDocumentEditKind<UserDocuments>.id.rawValue)) {
                guard let id = try? IntentID(bytes: bytes),
                    case .found(let payload) = try IntentRecords.payload(of: id, as: SharedDocumentEditKind<UserDocuments>.self, in: snapshot)
                else {
                    continue
                }
                edits.append(payload.edit.edit)
            }
            return edits
        }
    }

    /// A creation inside a space is stored with the space as its purpose, and its `settle` step queues the space's
    /// child event naming the room through the account's server; a standalone creation's `settle` queues nothing.
    @Test func roomCreatedInASpaceIsListedByTheSpaceWhenItsCreationSettles() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let inSpace = try await harness.submit(CreateRoomCommand(request: CreateRoomRequest(name: "Plans"), place: .inSpace(Self.space)), lane: .independent)
        let standalone = try await harness.submit(CreateRoomCommand(request: CreateRoomRequest(name: "Notes")), lane: .independent)
        let placed = try await Self.answered(inSpace, with: Self.created, harness)
        let alone = try await Self.answered(standalone, with: try RoomId("!alone:example.org"), harness)
        let own = OwnDevice(user: SendHarness.me, device: try DeviceId("SENDDEVICE"), account: harness.schema.store.account)
        let kind = CreateRoomKind(device: own, sender: harness.server, kinds: harness.kinds)

        // Act
        try await harness.write { txn throws(StoreFailure) in
            _ = try kind.runLocal(.settle, alone, in: &txn)
            _ = try kind.runLocal(.settle, placed, in: &txn)
        }
        let edits = try await Self.edits(harness)

        // Assert
        #expect(placed.purpose == .roomInSpace(Self.space))
        #expect(alone.purpose == .room)
        let fields = try SpaceChildFields(via: [SendHarness.me.server], order: nil, suggestion: .notSuggested)
        #expect(edits == [.spaceChild(space: Self.space, child: Self.created, .set(fields))])
    }

    /// A group New Message creates carries its first message (version 3): the command keeps it through its JSON form,
    /// the creation stores it, and the creation's `settle` queues the message's send in the new room with the command's
    /// transaction and content, so the message goes once the room exists and never without it.
    @Test func groupCreationQueuesItsFirstMessageWhenItSettles() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let first = FirstMessage(transaction: try TransactionId("groupfirst"), send: .random(), content: SendHarness.content("hello both"))
        let command = CreateRoomCommand(request: CreateRoomRequest(name: "Group"), firstMessage: first)
        let decoded = try CreateRoomCommand(json: try JSONDocument.parse(command.jsonValue().encoded()).root)
        let intent = try await harness.submit(command, lane: .independent)
        let created = try await Self.answered(intent, with: Self.created, harness)
        let own = OwnDevice(user: SendHarness.me, device: try DeviceId("SENDDEVICE"), account: harness.schema.store.account)
        let kind = CreateRoomKind(device: own, sender: harness.server, kinds: harness.kinds)

        // Act
        try await harness.write { txn throws(StoreFailure) in
            _ = try kind.runLocal(.settle, created, in: &txn)
        }
        let queued = try await harness.outgoing(first.transaction)
        let content = try await harness.content(first.transaction)

        // Assert
        #expect(decoded == command)
        #expect(created.firstMessage == first)
        guard case .found(let row) = queued else {
            Issue.record("the first message was not queued with the room")
            return
        }
        #expect(row.room == Self.created)
        #expect(content == first.content)
    }

    /// The command and the creation keep the space through their JSON forms at version 2, and a version 1 command, which
    /// has no `space`, reads as a standalone room.
    @Test func creationInASpaceKeepsTheSpaceThroughItsStoredForms() throws {
        // Arrange
        let command = CreateRoomCommand(request: CreateRoomRequest(name: "Plans"), place: .inSpace(Self.space))
        let earlier = #"{"request":{"name":"n","preset":"private_chat"}}"#
        let purpose = RoomCreationPurpose.roomInSpace(Self.space)

        // Act
        let decoded = try CreateRoomCommand(json: try JSONDocument.parse(command.jsonValue().encoded()).root)
        let versionOne = try CreateRoomCommand(json: try JSONDocument.parse(Array(earlier.utf8)).root)
        let purposeDecoded = try RoomCreationPurpose(json: try JSONDocument.parse(purpose.jsonValue().encoded()).root)

        // Assert
        #expect(decoded == command)
        #expect(command.jsonValue() == ["request": CreateRoomRequest(name: "Plans").jsonValue(), "space": "!space:example.org"])
        #expect(versionOne.place == .standalone)
        #expect(purposeDecoded == purpose)
        #expect(purpose.jsonValue() == ["inSpace": "!space:example.org"])
        #expect(CreateRoomCommand.payloadVersions == DeclaredPayloadVersions(oldestReadable: 1, current: 3))
        #expect(CreateRoomKind.payloadVersions == DeclaredPayloadVersions(oldestReadable: 1, current: 2))
    }
}

/// Why a placement test could not read what it needs.
enum PlacementTestFailure: Error {
    /// The creation intent is not in the store.
    case creationNotStored
}

/// The IDs of the intents of one kind, oldest first.
enum PlacementIntentsOfKind: StoreQuery {
    /// By kind.
    case byKind

    /// The kind.
    typealias Bindings = Parameters<String>
    /// The intent ID.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE kind = ? ORDER BY created_commit, rowid" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
