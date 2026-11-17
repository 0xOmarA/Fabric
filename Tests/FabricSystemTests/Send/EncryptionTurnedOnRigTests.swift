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

/// Turning encryption on protects what is sent next, from the press, through a production app host on the in-memory
/// server (DC 9.4; 2026-11-16 audit, A1). Alice turns encryption on in a room she shares unencrypted with Bob (nio's
/// decryptions, an `InteropDevice`) and at once sends one of each kind, a call's invite on the call's own lane among
/// them, while the server holds her `/sync`s, so the echo of the change does not reach her for a minute. The server has
/// the change from her `PUT`, so her host learns it by reading the room's state, not from the echo; nothing may reach the
/// server in clear, before or after the echo, and nio opens what she sent.
@Suite(.scratchDirectory)
struct EncryptionTurnedOnRigTests {
    /// Every kind sent between Turn On and its echo, held a minute; every kind but the reaction, which goes in clear where
    /// a message would be encrypted (DC 9.4's first named exception; the owner's report R19).
    @Test func everyKindSentBetweenTurnOnAndItsHeldEchoIsEncrypted() async throws {
        try await SendRig.with(named: "turned-on") { rig in
            // Arrange
            let bobAccount = try rig.model.registerUser("bob")
            let bob = try await InteropDevice(bobAccount, on: rig)
            let created = try await rig.call(.post, "createRoom", body: ["invite": [.string(rig.alice.user.userId.rawValue)]], as: bobAccount)
            let room = try RoomId(try #require(created.field("room_id")?.textValue))
            try await rig.settle()
            try await rig.membership("join", in: room)
            try await rig.settle()
            let anchorAnswer = try await rig.call(
                .put, "rooms/\(RigPath.segment(room.rawValue))/send/m.room.message/anchor1", body: ["msgtype": "m.text", "body": "the anchor"], as: bobAccount)
            let anchor = try EventId(try #require(anchorAnswer.field("event_id")?.textValue))
            try await rig.settle()
            let putsBefore = rig.puts(in: room).count
            rig.model.holdSyncs(of: rig.alice.user)

            // Act
            try await rig.submit(
                raw: SetStateCommand(
                    room: room, eventType: try EventType("m.room.encryption"), stateKey: StateKey(""),
                    content: JSONObject(members: [JSONObject.Member(key: "algorithm", value: "m.megolm.v1.aes-sha2")])),
                room: room)
            for kind in RigTurnedOnKind.allCases where kind != .reaction {
                let send = try kind.command(in: room, target: anchor, own: rig.alice.user.userId)
                try await rig.submit(raw: send, room: kind == .callInvite ? nil : room)
            }
            try await rig.settle()
            try await rig.rig.time.advance(by: .seconds(60))
            try await rig.settle()
            let whileHeld = rig.puts(in: room).dropFirst(putsBefore).map(\.type)
            rig.model.releaseSyncs(of: rig.alice.user)
            try await rig.settle()
            let all = rig.puts(in: room).dropFirst(putsBefore).map(\.type)
            let stored = rig.model.timeline(of: room).filter { $0.sender == rig.alice.user.userId.rawValue && $0.stateKey == nil }
            let opened = try await bob.open(room, on: rig)
            await bob.stop()

            // Assert
            #expect(whileHeld.allSatisfy { $0 == "m.room.encrypted" }, "sent in clear while the echo was held: \(whileHeld)")
            #expect(all.allSatisfy { $0 == "m.room.encrypted" }, "sent in clear: \(all)")
            #expect(stored.map(\.type) == Array(repeating: "m.room.encrypted", count: RigTurnedOnKind.allCases.count - 1))
            #expect(opened.contains { $0.body == "said right after turning encryption on" })
            #expect(opened.allSatisfy { $0.decrypted })
        }
    }
}

/// One kind sent at once after Turn On, built with the app's own builders.
enum RigTurnedOnKind: String, CaseIterable, Sendable {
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
    /// A call's invite, on the call's own lane.
    case callInvite

    /// Its command into `room`, relating to `target` where it relates.
    func command(in room: RoomId, target: EventId, own: UserId) throws -> SendRoomEventCommand {
        let document = RichDocument(blocks: [.paragraph([.text("said right after turning encryption on")])])
        switch self {
        case .text, .reply:
            let mode: ComposerContent.Mode = self == .reply ? .placed(.reply(to: target, .main)) : .placed(.main)
            return try ComposerContent.command(room: room, own: own, document: document, msgtype: .text, mode: mode, fallback: .root, names: NoMentionNames())
        case .reaction:
            let relation = JSONObject(members: [
                JSONObject.Member(key: "rel_type", value: "m.annotation"), JSONObject.Member(key: "event_id", value: .string(target.rawValue)),
                JSONObject.Member(key: "key", value: "👍"),
            ])
            return SendRoomEventCommand(
                room: room, transaction: .generate(), eventType: try EventType("m.reaction"),
                content: JSONObject(members: [JSONObject.Member(key: "m.relates_to", value: .object(relation))]), kind: .reaction, target: .event(target))
        case .sticker:
            let image = ImagePackImage(shortcode: "wave", url: try MxcUri("mxc://example.org/sticker"), body: "Waving hand")
            return try SendRoomEventCommand.sticker(room: room, image: image, relation: .none)
        case .location:
            let geo = try GeoURI(latitude: 51.5, longitude: -0.12, altitude: .unstated, uncertainty: .meters(20))
            return try SendRoomEventCommand.location(room: room, geo: geo, body: "Where I am", relation: .none)
        case .pollResponse:
            let relation = JSONObject(members: [
                JSONObject.Member(key: "rel_type", value: "m.reference"), JSONObject.Member(key: "event_id", value: .string(target.rawValue)),
            ])
            return SendRoomEventCommand(
                room: room, transaction: .generate(), eventType: try EventType("m.poll.response"),
                content: JSONObject(members: [
                    JSONObject.Member(key: "m.relates_to", value: .object(relation)), JSONObject.Member(key: "m.selections", value: ["answer-1"]),
                ]),
                kind: .poll, target: .event(target))
        case .callInvite:
            let content = JSONObject(members: [
                JSONObject.Member(key: "call_id", value: "turned-on-call"), JSONObject.Member(key: "party_id", value: "FABRIC"),
                JSONObject.Member(key: "version", value: "1"), JSONObject.Member(key: "lifetime", value: 60000),
                JSONObject.Member(key: "offer", value: ["type": "offer", "sdp": "v=0 c=IN IP4 192.0.2.7"]),
            ])
            return SendRoomEventCommand(
                room: room, transaction: .generate(), lane: .call(try CallID("turned-on-call")), eventType: try EventType("m.call.invite"), content: content,
                kind: .callSignal)
        }
    }
}
