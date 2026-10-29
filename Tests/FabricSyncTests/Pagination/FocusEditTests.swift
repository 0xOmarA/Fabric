import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// A link to an edit focuses the original (DC 7.5; `event_replacements.md`, "Permalinks": the client "should resolve this
/// reference to the original event"). The context loader reads the edit's cleartext `m.relates_to` in the relations
/// index, for a stored edit before any request and for an edit `/context` brought right after its island is merged, and
/// places the original, from the same island or through its own `/context`. The scripted server is the weaker oracle;
/// `FocusIntegrationTests` opens a link to an edit nio made against tuwunel.
@Suite(.scratchDirectory)
struct FocusEditTests {
    /// `/context` for an edit the store lacks brings the original before it: one request, and the placement names the
    /// original in the island, so the view centres the original rather than the edit's hidden row.
    @Test func focusOnAnUnstoredEditFetchesItsContextAndPlacesTheOriginal() async throws {
        // Arrange
        let room = try await EditRoom.make(tag: "fu")
        await room.fixture.server.script(.context, .body(room.contextOfEdit(withOriginal: true)))

        // Act
        let result = await room.fixture.controller.paginate(.focus(room.room, room.edit))
        let requests = await room.fixture.server.requests(.context)

        // Assert
        #expect(EditRoom.placed(result) == PlacedFocus(event: room.original, role: .island))
        #expect(requests.map(EditRoom.contextTarget) == [room.edit.rawValue])
    }

    /// Once the edit is stored, focusing on it again places the original from the store without a request.
    @Test func focusOnAStoredEditPlacesItsOriginalWithoutARequest() async throws {
        // Arrange
        let room = try await EditRoom.make(tag: "fs")
        await room.fixture.server.script(.context, .body(room.contextOfEdit(withOriginal: true)))
        _ = await room.fixture.controller.paginate(.focus(room.room, room.edit))

        // Act
        let result = await room.fixture.controller.paginate(.focus(room.room, room.edit))
        let requests = await room.fixture.server.requests(.context).count

        // Assert
        #expect(EditRoom.placed(result) == PlacedFocus(event: room.original, role: .island))
        #expect(requests == 1)
    }

    /// An encrypted edit carries its relation in the cleartext content, which the relations index reads without the
    /// payload: the link resolves to the original though nothing was decrypted.
    @Test func focusOnAnEncryptedEditResolvesThroughItsCleartextRelation() async throws {
        // Arrange
        let room = try await EditRoom.make(tag: "fc")
        await room.fixture.server.script(.context, .body(room.contextOfEdit(withOriginal: true, encrypted: true)))
        _ = await room.fixture.controller.paginate(.focus(room.room, room.edit))

        // Act
        let result = await room.fixture.controller.paginate(.focus(room.room, room.edit))

        // Assert
        #expect(EditRoom.placed(result) == PlacedFocus(event: room.original, role: .island))
        #expect(await room.fixture.server.requests(.context).count == 1)
    }

    /// `/context` for the edit brings the edit alone: the loader then asks `/context` for the original, which it places
    /// and names.
    @Test func focusOnAnEditWhoseOriginalIsOutsideItsContextFetchesTheOriginal() async throws {
        // Arrange
        let room = try await EditRoom.make(tag: "fo")
        await room.fixture.server.script(.context, .body(room.contextOfEdit(withOriginal: false)))
        await room.fixture.server.script(.context, .body(room.contextOfOriginal()))

        // Act
        let result = await room.fixture.controller.paginate(.focus(room.room, room.edit))
        let requests = await room.fixture.server.requests(.context)

        // Assert
        #expect(EditRoom.placed(result) == PlacedFocus(event: room.original, role: .island))
        #expect(requests.map(EditRoom.contextTarget) == [room.edit.rawValue, room.original.rawValue])
    }
}

/// A scripted room whose main holds its ten newest messages, and an older message and its edit that only `/context`
/// brings.
private struct EditRoom {
    /// The store, server and controller, with the relations index registered.
    let fixture: PaginationFixture
    /// The original message.
    let original: EventId
    /// Its edit.
    let edit: EventId

    /// The room.
    var room: RoomId {
        fixture.room.room
    }

    /// The room of `tag`.
    static func make(tag: String) async throws -> EditRoom {
        let index = RelationsIndex(ownUser: PaginationFixture.me, plaintext: TestPlaintexts())
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: tag, head: 31), projections: [index])
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        return EditRoom(fixture: fixture, original: try EventId("$\(tag)-original"), edit: try EventId("$\(tag)-edit"))
    }

    /// The `/context` answer around the edit, with the original before it when `withOriginal`; the edit is encrypted
    /// (its relation in the cleartext content) when `encrypted`.
    func contextOfEdit(withOriginal: Bool, encrypted: Bool = false) -> JSONValue {
        let editContent: JSONValue =
            encrypted
            ? [
                "algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AwgAEnAc", "device_id": "PEERDEVICE", "sender_key": "c2VuZGVya2V5",
                "session_id": "c2Vzc2lvbg", "m.relates_to": ["rel_type": "m.replace", "event_id": .string(original.rawValue)],
            ]
            : [
                "msgtype": "m.text", "body": "* lunch at one", "m.new_content": ["msgtype": "m.text", "body": "lunch at one"],
                "m.relates_to": ["rel_type": "m.replace", "event_id": .string(original.rawValue)],
            ]
        let editEvent = event(edit, type: encrypted ? "m.room.encrypted" : "m.room.message", at: 1_699_999_000_200, content: editContent)
        let before: [JSONValue] = withOriginal ? [originalEvent] : []
        return ["event": editEvent, "events_before": .array(before), "events_after": [], "start": "ctx-start", "end": "ctx-end"]
    }

    /// The `/context` answer around the original.
    func contextOfOriginal() -> JSONValue {
        ["event": originalEvent, "events_before": [], "events_after": [], "start": "orig-start", "end": "orig-end"]
    }

    /// The original message.
    private var originalEvent: JSONValue {
        event(original, type: "m.room.message", at: 1_699_999_000_100, content: ["msgtype": "m.text", "body": "lunch at noon"])
    }

    /// An event of the room's peer.
    private func event(_ id: EventId, type: String, at timestamp: Int64, content: JSONValue) -> JSONValue {
        .object(
            JSONObject(members: [
                JSONObject.Member(key: "event_id", value: .string(id.rawValue)),
                JSONObject.Member(key: "room_id", value: .string(room.rawValue)),
                JSONObject.Member(key: "sender", value: "@peer:server.example"),
                JSONObject.Member(key: "type", value: .string(type)),
                JSONObject.Member(key: "origin_server_ts", value: .number(JSONNumber(timestamp))),
                JSONObject.Member(key: "content", value: content),
            ]))
    }

    /// The event and role a focus placed, `nil` for any other result.
    static func placed(_ result: PaginationResult) -> PlacedFocus? {
        guard case .focused(.placed(let placement)) = result else {
            return nil
        }
        return PlacedFocus(event: placement.event, role: placement.role)
    }

    /// The event ID a logged `/context` request names in its path.
    static func contextTarget(_ request: ScriptedRequest) -> String {
        let path = request.target.split(separator: "?").first.map(String.init) ?? request.target
        let segments = path.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
        return segments.last ?? ""
    }
}

/// Where a focus placed its event, without the sequence's rowid.
private struct PlacedFocus: Sendable, Equatable {
    /// The event to centre on.
    let event: EventId
    /// Main or an island.
    let role: SequenceRole
}
