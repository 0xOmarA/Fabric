import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricRichText
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// Nothing reaches tuwunel readable from an encrypted room but the specification's envelope and the two named
/// exceptions (DC 9.4): Alice's Fabric sends one of every kind the send path carries into a room Bob's nio made encrypted,
/// plus a removal with a reason, and every event tuwunel stores from her is read back and held against
/// `ClearEnvelope`, the oracle written from the specification; every file it stores from her is downloaded and shown not
/// to hold the file's plaintext.
@Suite(.scratchDirectory)
struct NothingInClearWireTests {
    /// The kinds, their files and the removal, against the stored events and media.
    @Test func everyKindIntoAnEncryptedRoomShowsOnlyTheEnvelopeAndTheNamedExceptions() async throws {
        try await EngineFixture.with { fixture in
            // Arrange
            let bob = try await fixture.mediaPeer("bob")
            let room = try await fixture.sharedRoom(with: bob, encrypted: true)
            let anchor = try await bob.sendText("the anchor", to: room)
            let scratch = try TestScratch.newFolder(named: "media")
            let setup = SendSetup(fixture, temporary: try TestScratch.newFolder(named: "plain"))
            let owner = try await SendOwner.acquire(fixture, setup: setup)
            try await owner.settle(prefix: "e2ee.uploadKeys")
            try await owner.awaitJoin(room)
            let markers = WireKind.allCases.flatMap(\.markers)
            let first = try WireKind.text.command(in: room, target: anchor, own: fixture.alice, staging: owner.staging, scratch: scratch)
            let reason = "spam from the wire test"

            // Act
            let sent = try await owner.running { _ in
                try await owner.submit(first)
                guard case .sent(let firstEvent)? = try await owner.waitForSent(first.transaction, "the first text") else {
                    throw WireTestFailure.notSent("the first text")
                }
                var transactions: [TransactionId] = []
                for kind in WireKind.allCases where kind != .text {
                    let target = kind == .edit ? firstEvent : anchor
                    let send = try kind.command(in: room, target: target, own: fixture.alice, staging: owner.staging, scratch: scratch)
                    try await owner.submit(send)
                    transactions.append(send.transaction)
                }
                for transaction in transactions {
                    try await owner.waitForSent(transaction, "every kind")
                }
                let removal = try await owner.submit(
                    RedactCommand(room: room, target: .event(firstEvent), reason: .stated(reason), transaction: .generate()), lane: .serial(.room(room)))
                _ = try await owner.settled(removal, "the removal")
                return firstEvent
            }
            await owner.release()
            let stored = try await fixture.history(of: room).filter { $0.sender == fixture.alice && !Self.isState($0) }
            let uploads = try await fixture.net.proxy.log().filter { $0.method == "PUT" && $0.path.hasPrefix("/_matrix/media/v3/upload/") }.map(\.path)
            var downloaded: [Data] = []
            for path in Set(uploads) {
                let parts = path.dropFirst("/_matrix/media/v3/upload/".count).split(separator: "/")
                downloaded.append(try await fixture.download(try MxcUri("mxc://\(parts[0])/\(parts[1])")))
            }
            await bob.stop()

            // Assert
            let leaks = stored.flatMap { event in ClearEnvelope.leaks(type: event.type, content: event.content).map { "\(event.id): \($0)" } }
            #expect(leaks.isEmpty, "readable beyond the envelope: \(leaks)")
            #expect(stored.filter { $0.type == "m.room.redaction" }.count == 1)
            #expect(stored.filter { $0.type == "m.room.encrypted" }.count == WireKind.allCases.count - 1, "every kind but the reaction")
            #expect(stored.filter { $0.type == "m.reaction" }.map { ClearEnvelope.reactionKey(of: $0.content) } == ["👍"], "the reaction in clear, the first exception")
            #expect(stored.compactMap { ClearEnvelope.redactionReason(of: $0.content) } == [reason], "the removal's reason, the second exception")
            #expect(stored.contains { $0.type == "m.room.redaction" && Self.redacts($0.content) == sent.rawValue })
            #expect(Set(uploads).count == WireKind.allCases.map(\.markers.count).reduce(0, +), "every file and thumbnail went up once")
            for marker in markers {
                #expect(!downloaded.contains { $0.range(of: Data(marker.utf8)) != nil }, "\(marker) is stored readable")
            }
        }
    }

    /// Whether `event` is a state event (the room's own, from the join).
    static func isState(_ event: ServerEvent) -> Bool {
        event.type.hasPrefix("m.room.member") || event.type == "m.room.create" || event.type == "m.room.power_levels"
    }

    /// The `redacts` of a redaction's content.
    static func redacts(_ content: JSONValue) -> String? {
        guard case .object(let object) = content, case .string(let id)? = object["redacts"] else {
            return nil
        }
        return id
    }
}

/// One kind the send path carries, built with the app's own builders.
enum WireKind: String, CaseIterable, Sendable {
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
    /// A picture with its thumbnail.
    case image
    /// A file.
    case file
    /// A voice message.
    case voice
    /// A video with its thumbnail.
    case video
    /// An answer to a poll.
    case pollResponse
    /// A call's invite, on the call's lane.
    case callInvite

    /// The plaintext markers of the files it uploads.
    var markers: [String] {
        switch self {
        case .image, .video: ["NEVER-CLEAR-\(rawValue)-FILE", "NEVER-CLEAR-\(rawValue)-THUMB"]
        case .file, .voice: ["NEVER-CLEAR-\(rawValue)-FILE"]
        case .text, .emote, .reply, .thread, .edit, .reaction, .sticker, .location, .pollResponse, .callInvite: []
        }
    }

    /// Its command into `room`, relating to `target` where it relates.
    func command(in room: RoomId, target: EventId, own: UserId, staging: URL, scratch: URL) throws -> SendRoomEventCommand {
        let document = RichDocument(blocks: [.paragraph([.text("secret words of the \(rawValue)")])])
        switch self {
        case .text, .emote, .reply, .thread, .edit:
            let msgtype: TextMsgtype = self == .emote ? .emote : .text
            let mode: ComposerContent.Mode =
                switch self {
                case .reply: .placed(.reply(to: target, .main))
                case .thread: .placed(.thread(root: target))
                case .edit: .edit(target, mentions: DocumentMentions(users: [], room: .absent))
                case .text, .emote, .reaction, .sticker, .location, .image, .file, .voice, .video, .pollResponse, .callInvite: .placed(.main)
                }
            return try ComposerContent.command(room: room, own: own, document: document, msgtype: msgtype, mode: mode, fallback: .root, names: NoMentionNames())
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
        case .callInvite:
            let content = JSONObject(members: [
                JSONObject.Member(key: "call_id", value: "never-clear-call"), JSONObject.Member(key: "party_id", value: "FABRIC"),
                JSONObject.Member(key: "version", value: "1"), JSONObject.Member(key: "lifetime", value: 60000),
                JSONObject.Member(key: "offer", value: ["type": "offer", "sdp": "v=0 secret session words"]),
            ])
            return SendRoomEventCommand(
                room: room, transaction: .generate(), lane: .call(try CallID("never-clear-call")), eventType: try EventType("m.call.invite"),
                content: content, kind: .callSignal)
        case .image, .file, .voice, .video:
            let file = try MediaCases.stage(Self.bytes(markers[0]), mimeType: mimeType, into: staging, scratch: scratch)
            let thumbnail = try markers.dropFirst().first.map { try MediaCases.stage(Self.bytes($0), mimeType: "image/jpeg", into: staging, scratch: scratch) }
            let prepared = PreparedAttachment(
                content: file, kind: attachmentKind, mimeType: try MIMEType(mimeType), size: try ByteCount(file.size),
                geometry: thumbnail == nil ? .none : .pixels(try PixelSize(width: 640, height: 480)),
                duration: attachmentKind == .audio || attachmentKind == .video ? .measured(try MediaDuration(milliseconds: 4000)) : .none,
                thumbnail: try thumbnail.map { .staged($0, try PixelSize(width: 32, height: 24)) } ?? .unavailable(.notApplicable),
                name: SafeFileName(untrusted: "secret-\(rawValue)", sniffedExtension: .unknown))
            return SendRoomEventCommand(
                room: room, transaction: .generate(), eventType: try EventType("m.room.message"), content: AttachmentContent.content(of: prepared, caption: .none),
                kind: .media, attachment: .media(prepared.files))
        }
    }

    /// The plaintext of a file: its marker, repeated.
    static func bytes(_ marker: String) -> Data {
        Data(String(repeating: marker, count: 64).utf8)
    }

    /// The attachment kind of a media case.
    private var attachmentKind: AttachmentKind {
        switch self {
        case .image: .image
        case .video: .video
        case .voice: .audio
        case .file, .text, .emote, .reply, .thread, .edit, .reaction, .sticker, .location, .pollResponse, .callInvite: .file
        }
    }

    /// The MIME type of a media case.
    private var mimeType: String {
        switch self {
        case .image: "image/png"
        case .video: "video/mp4"
        case .voice: "audio/ogg"
        case .file, .text, .emote, .reply, .thread, .edit, .reaction, .sticker, .location, .pollResponse, .callInvite: "application/pdf"
        }
    }
}

/// Why the wire test stopped.
enum WireTestFailure: Error {
    /// A send did not reach `sent`.
    case notSent(String)
}
