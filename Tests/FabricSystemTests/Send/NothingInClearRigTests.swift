import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import Testing

/// Nothing goes in clear into an encrypted room, through a production app host on the in-memory server (DC 9.2, 9.4,
/// 12.4; 2026-11-15 audit, A5 and decisions D1, D2). Bob, an `InteropDevice` whose decryptions are nio's, invites Alice;
/// her host accepts and sends at once while the server holds her `/sync`s, so all it knows of the room is the invitation:
/// the message must leave only encrypted, whether the invitation showed the room's encryption or the room turned
/// encrypted after it. Then one of every kind she sends into an encrypted room is read back from the server's own copy
/// against `ClearEnvelope`, the oracle written from the specification.
@Suite(.scratchDirectory)
struct NothingInClearRigTests {
    /// The invitation shows `m.room.encryption`: Alice joins and sends at once with no sync answered, and the server holds
    /// only an `m.room.encrypted` from her, which nio opens.
    @Test func anInvitationThatShowsEncryptionIsAnsweredAtOnceOnlyEncrypted() async throws {
        try await SendRig.with(named: "invited-encrypted") { rig in
            // Arrange
            let bobAccount = try rig.model.registerUser("bob")
            let bob = try await InteropDevice(bobAccount, on: rig)
            let room = try await Self.room(by: bobAccount, inviting: rig, encrypted: true)
            try await rig.settle()
            rig.model.holdSyncs(of: rig.alice.user)

            // Act
            try await rig.membership("join", in: room)
            try await rig.send("answered at once", in: room)
            try await rig.settle()
            let whileHeld = rig.puts(in: room).map(\.type)
            let stored = Self.storedFromAlice(in: room, rig: rig)
            rig.model.releaseSyncs(of: rig.alice.user)
            try await rig.settle()
            let opened = try await bob.open(room, on: rig)
            await bob.stop()

            // Assert
            #expect(whileHeld == ["m.room.encrypted"])
            #expect(stored.map(\.type) == ["m.room.encrypted"])
            #expect(stored.flatMap { ClearEnvelope.leaks(type: $0.type, content: $0.content) }.isEmpty)
            #expect(opened.map(\.body) == ["answered at once"])
        }
    }

    /// The invitation does not show encryption and Bob turns it on after inviting: Alice joins and sends at once with no
    /// sync answered. Her host asks the room's encryption before the first send instead of guessing clear, and the server
    /// holds only an `m.room.encrypted` from her, which nio opens.
    @Test func aRoomThatTurnsEncryptedAfterTheInvitationIsAnsweredOnlyEncrypted() async throws {
        try await SendRig.with(named: "invited-turns-encrypted") { rig in
            // Arrange
            let bobAccount = try rig.model.registerUser("bob")
            let bob = try await InteropDevice(bobAccount, on: rig)
            let room = try await Self.room(by: bobAccount, inviting: rig, encrypted: false)
            try await rig.settle()
            try await rig.call(
                .put, "rooms/\(RigPath.segment(room.rawValue))/state/m.room.encryption/", body: ["algorithm": "m.megolm.v1.aes-sha2"], as: bobAccount)
            rig.model.holdSyncs(of: rig.alice.user)
            let path = "/_matrix/client/v3/rooms/\(RigPath.segment(room.rawValue))/"

            // Act
            try await rig.membership("join", in: room)
            try await rig.send("answered at once", in: room)
            try await rig.settle()
            let whileHeld = rig.puts(in: room).map(\.type)
            let encryptionReads = rig.requests(.get, under: path, ending: "/state/m.room.encryption/")
            rig.model.releaseSyncs(of: rig.alice.user)
            try await rig.settle()
            let stored = Self.storedFromAlice(in: room, rig: rig)
            let opened = try await bob.open(room, on: rig)
            await bob.stop()

            // Assert
            #expect(encryptionReads >= 1, "the room's encryption was asked before the first send")
            #expect(whileHeld.allSatisfy { $0 == "m.room.encrypted" })
            #expect(stored.map(\.type) == ["m.room.encrypted"])
            #expect(stored.flatMap { ClearEnvelope.leaks(type: $0.type, content: $0.content) }.isEmpty)
            #expect(opened.map(\.body) == ["answered at once"])
        }
    }

    /// One of every kind that carries no file, sent into an encrypted room, then a removal of the first with a reason: the
    /// server's copy of each shows only the envelope, the reaction's emoji and the removal's reason. (The files go up on
    /// tuwunel in `NothingInClearWireTests`.)
    @Test func everyKindIntoAnEncryptedRoomShowsOnlyTheEnvelopeAndTheNamedExceptions() async throws {
        try await SendRig.with(named: "every-kind") { rig in
            // Arrange
            let bobAccount = try rig.model.registerUser("bob")
            let bob = try await InteropDevice(bobAccount, on: rig)
            let room = try await Self.room(by: bobAccount, inviting: rig, encrypted: true)
            try await rig.settle()
            try await rig.membership("join", in: room)
            try await rig.settle()
            let anchorAnswer = try await rig.call(
                .put, "rooms/\(RigPath.segment(room.rawValue))/send/m.room.message/anchor1", body: ["msgtype": "m.text", "body": "the anchor"], as: bobAccount)
            let anchor = try EventId(try #require(anchorAnswer.field("event_id")?.textValue))
            try await rig.settle()
            let reason = "spam from the rig test"

            // Act
            try await rig.submit(raw: try RigKind.text.command(in: room, target: anchor, own: rig.alice.user.userId), room: room)
            try await rig.settle()
            let first = try EventId(try #require(Self.storedFromAlice(in: room, rig: rig).first?.eventId))
            for kind in RigKind.allCases where kind != .text {
                try await rig.submit(raw: try kind.command(in: room, target: kind == .edit ? first : anchor, own: rig.alice.user.userId), room: room)
            }
            try await rig.settle()
            try await rig.submit(raw: RedactCommand(room: room, target: .event(first), reason: .stated(reason), transaction: .generate()), room: room)
            try await rig.settle()
            let stored = Self.storedFromAlice(in: room, rig: rig)
            await bob.stop()

            // Assert
            let leaks = stored.flatMap { event in ClearEnvelope.leaks(type: event.type, content: event.content).map { "\(event.eventId): \($0)" } }
            #expect(leaks.isEmpty, "readable beyond the envelope: \(leaks)")
            #expect(stored.filter { $0.type == "m.room.encrypted" }.count == RigKind.allCases.count - 1, "every kind but the reaction")
            #expect(stored.filter { $0.type == "m.room.redaction" }.count == 1)
            #expect(stored.filter { $0.type == "m.reaction" }.map { ClearEnvelope.reactionKey(of: $0.content) } == ["👍"], "the reaction in clear, the first exception")
            #expect(stored.compactMap { ClearEnvelope.redactionReason(of: $0.content) } == [reason], "the removal's reason, the second exception")
        }
    }

    /// A room Bob creates inviting Alice, with `m.room.encryption` in its initial state when `encrypted`.
    static func room(by bob: ModelAccount, inviting rig: SendRig, encrypted: Bool) async throws -> RoomId {
        var body: [String: JSONValue] = ["invite": [.string(rig.alice.user.userId.rawValue)]]
        if encrypted {
            body["initial_state"] = [["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]]]
        }
        let created = try await rig.call(.post, "createRoom", body: .object(JSONObject(members: body.map { JSONObject.Member(key: JSONKey($0.key), value: $0.value) })), as: bob)
        return try RoomId(try #require(created.field("room_id")?.textValue))
    }

    /// The server's copy of every event Alice sent into `room` that is not state, in order.
    static func storedFromAlice(in room: RoomId, rig: SendRig) -> [ModelEvent] {
        rig.model.timeline(of: room).filter { $0.sender == rig.alice.user.userId.rawValue && $0.stateKey == nil }
    }
}

/// One kind without a file, built with the app's own builders.
enum RigKind: String, CaseIterable, Sendable {
    /// A text message.
    case text
    /// An emote.
    case emote
    /// A reply.
    case reply
    /// A message in a thread.
    case thread
    /// An edit of the first text.
    case edit
    /// A reaction.
    case reaction
    /// A sticker.
    case sticker
    /// A location.
    case location
    /// An answer to a poll.
    case pollResponse

    /// Its command into `room`, relating to `target` where it relates.
    func command(in room: RoomId, target: EventId, own: UserId) throws -> SendRoomEventCommand {
        let document = RichDocument(blocks: [.paragraph([.text("secret words of the \(rawValue)")])])
        switch self {
        case .text: return try Self.composed(room, own, document, .text, .placed(.main))
        case .emote: return try Self.composed(room, own, document, .emote, .placed(.main))
        case .reply: return try Self.composed(room, own, document, .text, .placed(.reply(to: target, .main)))
        case .thread: return try Self.composed(room, own, document, .text, .placed(.thread(root: target)))
        case .edit: return try Self.composed(room, own, document, .text, .edit(target, mentions: DocumentMentions(users: [], room: .absent)))
        case .reaction:
            let relation = JSONObject(members: [
                JSONObject.Member(key: "rel_type", value: "m.annotation"), JSONObject.Member(key: "event_id", value: .string(target.rawValue)),
                JSONObject.Member(key: "key", value: "👍"),
            ])
            return SendRoomEventCommand(
                room: room, transaction: .generate(), eventType: try EventType("m.reaction"),
                content: JSONObject(members: [JSONObject.Member(key: "m.relates_to", value: .object(relation))]), kind: .reaction, target: .event(target))
        case .sticker:
            let image = ImagePackImage(shortcode: "wave", url: try MxcUri("mxc://example.org/sticker"), body: "secret sticker words")
            return try SendRoomEventCommand.sticker(room: room, image: image, relation: .none)
        case .location:
            let geo = try GeoURI(latitude: 51.5, longitude: -0.12, altitude: .unstated, uncertainty: .meters(20))
            return try SendRoomEventCommand.location(room: room, geo: geo, body: "secret place words", relation: .none)
        case .pollResponse:
            let relation = JSONObject(members: [
                JSONObject.Member(key: "rel_type", value: "m.reference"), JSONObject.Member(key: "event_id", value: .string(target.rawValue)),
            ])
            return SendRoomEventCommand(
                room: room, transaction: .generate(), eventType: try EventType("m.poll.response"),
                content: JSONObject(members: [
                    JSONObject.Member(key: "m.relates_to", value: .object(relation)), JSONObject.Member(key: "m.selections", value: ["secret-answer"]),
                ]),
                kind: .poll, target: .event(target))
        }
    }

    /// A composer send of `document`.
    private static func composed(
        _ room: RoomId, _ own: UserId, _ document: RichDocument, _ msgtype: TextMsgtype, _ mode: ComposerContent.Mode
    ) throws -> SendRoomEventCommand {
        try ComposerContent.command(room: room, own: own, document: document, msgtype: msgtype, mode: mode, fallback: .root, names: NoMentionNames())
    }
}
