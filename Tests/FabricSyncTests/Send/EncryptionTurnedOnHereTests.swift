import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricRichText
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// Turning encryption on protects what is sent next, from the press (DC 9.4; 2026-11-16 audit, A1). The person turns
/// encryption on in an unencrypted room (Room Settings' Turn On queues `SetStateCommand` of `m.room.encryption` on the
/// room's lane) and at once sends one thing of each kind, a call's invite on the call's own lane among them, while the
/// server's echo of the change is held for a minute: either the server has the change already (its state reads answer it,
/// the change's ten-second wait ends by reading the key back) or it does not yet (they answer 404). Nothing may leave in
/// clear, no file may go up in plaintext, and once the echo arrives each send is planned encrypted.
///
/// Until 2026-11-16 nothing marked the room from the press: a call's invite went out in clear at once, and a message
/// after the change's read-back went out in clear while the echo lagged.
@Suite(.scratchDirectory)
struct EncryptionTurnedOnHereTests {
    /// How long the echo is held.
    static let held = Duration.seconds(60)

    /// One kind sent between the press and the echo: never in clear, planned encrypted once the echo arrives. Every kind
    /// but the reaction, which is sent in clear in every room (DC 9.4's first named exception; the owner's report R19).
    @Test(arguments: TurnedOnKind.allCases.filter { $0 != .reaction }, ServerHolds.allCases)
    func aSendBetweenTurnOnAndItsEchoIsNeverInClear(_ kind: TurnedOnKind, _ server: ServerHolds) async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        try await harness.createOlmAccount()
        server.script(harness.server)
        let room = SendHarness.room
        let staged = try kind.staged(into: harness.staging)
        try await harness.submit(try Self.turnOn(), lane: .serial(.room(room)))
        let send = try kind.command(staged)
        try await harness.submit(send)
        let expected = try await harness.read { snapshot throws(StoreFailure) -> Bool in
            guard case .interned(let nid) = try snapshot.lookup(room) else {
                return false
            }
            return try ExpectedEncryption.isExpected(nid, in: snapshot)
        }

        // Act
        let run = try await harness.launch()
        var waited = Duration.zero
        while waited < Self.held {
            await harness.time.advance(by: .seconds(5))
            waited += .seconds(5)
            try await run.settle()
        }
        let putsWhileHeld = harness.server.puts.map(\.eventType)
        let uploadsWhileHeld = harness.server.uploads
        try await harness.join(room, state: try UnreadFixture.baseState(of: room) + [try Self.echo(of: harness.server.stateWrites.count)])
        try await run.settle()
        await run.stop()

        // Assert
        #expect(expected, "the room is expected encrypted from the press")
        #expect(harness.server.stateWrites.map(\.eventType).first == "m.room.encryption")
        #expect(putsWhileHeld.allSatisfy { $0 == "m.room.encrypted" }, "sent in clear while the echo was held: \(putsWhileHeld)")
        #expect(harness.server.puts.allSatisfy { $0.eventType == "m.room.encrypted" })
        #expect(!(uploadsWhileHeld + harness.server.uploads).contains { staged.plaintexts.contains($0.bytes) }, "a file went up in plaintext")
        #expect(try await EncryptedCreationOrderTests.isPlannedEncrypted(harness), "planned encrypted once the echo arrived")
    }

    /// A change of another state type marks nothing: the room's later messages still go out as the room is.
    @Test func anotherStateChangeLeavesTheRoomAsItIs() async throws {
        // Arrange
        let harness = try await SendHarness.make(binding: .bound)
        let topic = SetStateCommand(
            room: SendHarness.room, eventType: try EventType("m.room.topic"), stateKey: StateKey(""),
            content: JSONObject(members: [JSONObject.Member(key: "topic", value: "plans")]))

        // Act
        try await harness.submit(topic, lane: .serial(.room(SendHarness.room)))
        let expected = try await harness.read { snapshot throws(StoreFailure) -> Bool in
            guard case .interned(let nid) = try snapshot.lookup(SendHarness.room) else {
                return false
            }
            return try ExpectedEncryption.isExpected(nid, in: snapshot)
        }

        // Assert
        #expect(!expected)
    }

    /// Room Settings' Turn On, as `RoomSettingsStates.textCommand` builds it.
    static func turnOn() throws -> SetStateCommand {
        SetStateCommand(
            room: SendHarness.room, eventType: try EventType("m.room.encryption"), stateKey: StateKey(""),
            content: JSONObject(members: [JSONObject.Member(key: "algorithm", value: "m.megolm.v1.aes-sha2")]))
    }

    /// The server's echo of the change: the event its last `PUT` answered (`$state-<n>` for the server's n-th state write;
    /// a change whose read-back found nothing was put again).
    static func echo(of write: Int) throws -> Decoded<TimelineEvent> {
        try RoomEvents.state(
            "m.room.encryption", "", #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, id: "$state-\(write)", sender: SendHarness.me.rawValue, in: SendHarness.room)
    }
}

/// Whether the server already holds the change while its echo is held.
enum ServerHolds: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// Its state reads answer the change (the read-back with the content, the encryption read with the event).
    case theChange
    /// Its state reads answer 404: the change has not reached it yet.
    case nothingYet

    /// The name in a test's arguments.
    var testDescription: String { rawValue }

    /// Scripts `server`'s state reads.
    func script(_ server: ScriptedSendServer) {
        guard case .theChange = self else {
            return
        }
        let room = SendHarness.room
        guard let type = try? EventType("m.room.encryption") else {
            return
        }
        let readBack = "GET \(ScriptedSendServer.path(of: GetRoomStateWithKey(roomId: room, eventType: type, stateKey: StateKey(""), format: nil)))"
        let asEvent = "GET \(ScriptedSendServer.path(of: GetRoomStateWithKey(roomId: room, eventType: type, stateKey: StateKey(""), format: .event)))"
        server.script(readBack, first: Array(repeating: .json(#"{"algorithm":"m.megolm.v1.aes-sha2"}"#), count: 40))
        server.script(
            asEvent,
            first: Array(
                repeating: .json(
                    #"{"type":"m.room.encryption","state_key":"","event_id":"$state-1","room_id":"\#(room.rawValue)","sender":"\#(SendHarness.me.rawValue)","origin_server_ts":1700000000000,"content":{"algorithm":"m.megolm.v1.aes-sha2"}}"#
                ), count: 40))
    }
}

/// One kind sent at once after Turn On.
enum TurnedOnKind: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// A text message.
    case text
    /// A reply.
    case reply
    /// A reaction.
    case reaction
    /// A sticker.
    case sticker
    /// A location.
    case location
    /// An answer to a poll.
    case pollResponse
    /// A file.
    case file
    /// A picture with its thumbnail.
    case image
    /// A call's invite, on the call's own lane.
    case callInvite
    /// An in-room verification request, on the room's verification lane.
    case verificationRequest

    /// The event the relations point at.
    static let target = try! EventId("$target:example.org")

    /// The name in a test's arguments.
    var testDescription: String { rawValue }

    /// The files it stages, with their plaintexts.
    func staged(into staging: URL) throws -> (file: StagedUpload?, thumbnail: StagedUpload?, plaintexts: [[UInt8]]) {
        switch self {
        case .file:
            let file = Data("the file's plaintext".utf8)
            return (try SendLimitFailureTests.stage(file, into: staging), nil, [Array(file)])
        case .image:
            let file = Data("the picture's plaintext".utf8)
            let thumbnail = Data("the thumbnail's plaintext".utf8)
            return (try SendLimitFailureTests.stage(file, into: staging), try SendLimitFailureTests.stage(thumbnail, into: staging), [Array(file), Array(thumbnail)])
        case .text, .reply, .reaction, .sticker, .location, .pollResponse, .callInvite, .verificationRequest:
            return (nil, nil, [])
        }
    }

    /// Its command into the harness's room, as the app builds it.
    func command(_ staged: (file: StagedUpload?, thumbnail: StagedUpload?, plaintexts: [[UInt8]])) throws -> SendRoomEventCommand {
        let room = SendHarness.room
        let document = RichDocument(blocks: [.paragraph([.text("said right after turning encryption on")])])
        switch self {
        case .text, .reply:
            let mode: ComposerContent.Mode = self == .reply ? .placed(.reply(to: Self.target, .main)) : .placed(.main)
            return try ComposerContent.command(
                room: room, own: SendHarness.me, document: document, msgtype: .text, mode: mode, fallback: .root, names: NoMentionNames())
        case .reaction:
            let relation = JSONObject(members: [
                JSONObject.Member(key: "rel_type", value: "m.annotation"), JSONObject.Member(key: "event_id", value: .string(Self.target.rawValue)),
                JSONObject.Member(key: "key", value: "👍"),
            ])
            return SendRoomEventCommand(
                room: room, transaction: .generate(), eventType: try EventType("m.reaction"),
                content: JSONObject(members: [JSONObject.Member(key: "m.relates_to", value: .object(relation))]), kind: .reaction, target: .event(Self.target))
        case .sticker:
            return try SendRoomEventCommand.sticker(
                room: room, image: ImagePackImage(shortcode: "wave", url: try MxcUri("mxc://example.org/sticker"), body: "Waving hand"), relation: .none)
        case .location:
            let geo = try GeoURI(latitude: 51.5, longitude: -0.12, altitude: .unstated, uncertainty: .meters(20))
            return try SendRoomEventCommand.location(room: room, geo: geo, body: "Where I am", relation: .none)
        case .pollResponse:
            let relation = JSONObject(members: [
                JSONObject.Member(key: "rel_type", value: "m.reference"), JSONObject.Member(key: "event_id", value: .string(Self.target.rawValue)),
            ])
            return SendRoomEventCommand(
                room: room, transaction: .generate(), eventType: try EventType("m.poll.response"),
                content: JSONObject(members: [
                    JSONObject.Member(key: "m.relates_to", value: .object(relation)), JSONObject.Member(key: "m.selections", value: ["answer-1"]),
                ]),
                kind: .poll, target: .event(Self.target))
        case .file, .image:
            guard let file = staged.file else {
                throw SendHarnessError.malformed("no staged file")
            }
            return SendRoomEventCommand(
                room: room, transaction: .generate(), eventType: try EventType("m.room.message"),
                content: JSONObject(members: [
                    JSONObject.Member(key: "msgtype", value: self == .image ? "m.image" : "m.file"), JSONObject.Member(key: "body", value: "secret.bin"),
                ]),
                kind: .media, attachment: .media(MediaFiles(file: file, thumbnail: staged.thumbnail)))
        case .callInvite:
            let content = JSONObject(members: [
                JSONObject.Member(key: "call_id", value: "call-1"), JSONObject.Member(key: "party_id", value: "SENDDEVICE"),
                JSONObject.Member(key: "version", value: "1"), JSONObject.Member(key: "lifetime", value: 60000),
                JSONObject.Member(key: "offer", value: ["type": "offer", "sdp": "v=0 c=IN IP4 192.0.2.7"]),
            ])
            return SendRoomEventCommand(
                room: room, transaction: .generate(), lane: .call(try CallID("call-1")), eventType: try EventType("m.call.invite"), content: content,
                kind: .callSignal)
        case .verificationRequest:
            let peer = UnreadFixture.alice
            let content = RoomMessageContent(
                body: "verify", kind: .keyVerificationRequest(InRoomVerificationRequest(fromDevice: try DeviceId("SENDDEVICE"), methods: [.sasV1], to: peer)))
            guard case .object(let object) = content.jsonValue() else {
                throw SendHarnessError.malformed("the request content is not an object")
            }
            return SendRoomEventCommand(
                room: room, transaction: .generate(), lane: .verification(.request(to: peer)), eventType: try EventType("m.room.message"), content: object,
                kind: .verification)
        }
    }
}
