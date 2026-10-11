import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricRichText
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// Replies in an encrypted room composed into the production window (DC 8.6, 8.8; EI 1.20, S7): the reply row reads
/// its target from the event's cleartext `m.relates_to` and never from the decrypted payload (spec "Forming
/// relationships between events": a payload copy is ignored, also when there is no cleartext copy), the shown
/// account's lease fetches the target by ID through the app's `LeaseEventLoading` and the runtime's `EventLoader`, the
/// owner's decryption opens the fetched target with the session this device holds, and the quote shows its text. The
/// plaintext case is `ReplyFetchCompositionTests`; these fail when the timeline source stops reading a decrypted
/// reply's cleartext relation, or starts following a relation inside the payload.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct EncryptedReplyFetchCompositionTests {
    /// Alice's encrypted reply keeps `m.relates_to` in the clear content beside the ciphertext, and its decrypted
    /// payload has none: the row reads the target from the clear content, fetches it once by ID, and the quote shows
    /// its decrypted text.
    @Test func decryptedReplyWithItsRelationOnlyInTheClearContentFetchesItByIdAndTheQuoteResolves() async throws {
        // Arrange
        let room = try EncryptedReplyRoom(relation: .clearOnly)
        let open = try await OpenWindow.launch(rooms: 0) { scene, account in
            try await room.place(in: scene, account: account.key)
        }
        open.scene.transport.answer(.get, room.targetPath, status: 200, body: room.targetJSON)

        // Act
        try await open.showRoomWithRows(room.room)
        await open.scene.settle { if case .shown = ReplyFetchCompositionTests.quote(in: open.window.timeline.displayed)?.target { true } else { false } }
        let shown = EncryptedReplyShown(items: open.window.timeline.displayed)
        let fetches = open.scene.transport.paths.filter { $0 == room.targetPath }.count
        await open.close()

        // Assert
        #expect(shown.quotedEvent == room.target)
        #expect(shown.quotedDocument == RichContent.document(plainBody: EncryptedReplyRoom.targetBody))
        #expect(shown.replyDocument == RichContent.document(plainBody: EncryptedReplyRoom.replyBody))
        #expect(shown.messages == 1)
        #expect(fetches == 1)
    }

    /// Alice's encrypted reply names the target in its clear content and another event inside the payload: the
    /// cleartext copy wins, so the row fetches only the target by ID and the quote shows its decrypted text; the event
    /// the payload names is never asked for.
    @Test func decryptedReplyWithRelationsInBothPlacesQuotesTheClearContentsTarget() async throws {
        // Arrange
        let room = try EncryptedReplyRoom(relation: .clearAndPayload)
        let open = try await OpenWindow.launch(rooms: 0) { scene, account in
            try await room.place(in: scene, account: account.key)
        }
        open.scene.transport.answer(.get, room.targetPath, status: 200, body: room.targetJSON)

        // Act
        try await open.showRoomWithRows(room.room)
        await open.scene.settle { if case .shown = ReplyFetchCompositionTests.quote(in: open.window.timeline.displayed)?.target { true } else { false } }
        let shown = EncryptedReplyShown(items: open.window.timeline.displayed)
        let paths = open.scene.transport.paths
        await open.close()

        // Assert
        #expect(shown.quotedEvent == room.target)
        #expect(shown.quotedDocument == RichContent.document(plainBody: EncryptedReplyRoom.targetBody))
        #expect(paths.filter { $0 == room.targetPath }.count == 1)
        #expect(paths.filter { $0 == room.decoyPath }.isEmpty)
    }

    /// Alice's encrypted reply names its target only inside the ciphertext: the spec has clients ignore that copy, so
    /// the row shows the decrypted text with no quote. The quote is read in the row's own snapshot, so a row shown
    /// without one stays without one, and nothing is fetched by ID.
    @Test func decryptedReplyNamingItsTargetOnlyInThePayloadQuotesNothing() async throws {
        // Arrange
        let room = try EncryptedReplyRoom(relation: .payloadOnly)
        let open = try await OpenWindow.launch(rooms: 0) { scene, account in
            try await room.place(in: scene, account: account.key)
        }
        open.scene.transport.answer(.get, room.targetPath, status: 200, body: room.targetJSON)

        // Act
        try await open.showRoomWithRows(room.room)
        await open.scene.settle { EncryptedReplyShown(items: open.window.timeline.displayed).messages == 1 }
        let shown = EncryptedReplyShown(items: open.window.timeline.displayed)
        let fetches = open.scene.transport.paths.filter { $0 == room.targetPath }.count
        await open.close()

        // Assert
        #expect(shown.replyDocument == RichContent.document(plainBody: EncryptedReplyRoom.replyBody))
        #expect(shown.quotedEvent == nil)
        #expect(fetches == 0)
    }
}

/// What the timeline shows of the reply: its decrypted text, the event its quote names and the quoted text.
@MainActor
private struct EncryptedReplyShown {
    /// The event the reply row's quote names; `nil` when no row quotes anything.
    let quotedEvent: EventId?
    /// The quoted message's document; `nil` while the quote does not show a message.
    let quotedDocument: RichDocument?
    /// The reply row's own document; `nil` when no message row shows.
    let replyDocument: RichDocument?
    /// The message rows.
    let messages: Int

    /// What `items` show.
    init(items: [TimelineItem]) {
        let quote = ReplyFetchCompositionTests.quote(in: items)
        quotedEvent = quote?.event
        quotedDocument = if case .shown(.message(let message))? = quote?.target { message.document } else { nil }
        let rows = items.compactMap { item -> MessageItem? in if case .message(let message) = item.content { message } else { nil } }
        replyDocument = rows.first?.document
        messages = rows.count
    }
}

/// Where Alice's reply carries `m.relates_to`.
private enum ReplyRelationPlacement: Sendable {
    /// In the clear `content` beside the ciphertext, naming the target; the payload's content has none.
    case clearOnly
    /// In the clear `content`, naming the target, and inside the payload, naming the decoy.
    case clearAndPayload
    /// Inside the payload only, naming the target.
    case payloadOnly
}

/// An encrypted room the account's user and Alice joined, Alice's Megolm session this device holds (restored from the
/// key backup before the app launched), Alice's encrypted reply at the live end, decrypted as the sync batch's step 5
/// decrypts it, and the encrypted message it replies to, which the store never received and the homeserver serves by
/// ID.
private struct EncryptedReplyRoom: Sendable {
    /// The target's text.
    static let targetBody = "lunch at noon?"
    /// The reply's text.
    static let replyBody = "sure"

    /// The room.
    let room: RoomId
    /// The target.
    let target: EventId
    /// The reply.
    let reply: EventId
    /// The path of the target's fetch, as the wire sees it.
    let targetPath: String
    /// The path of the fetch of the decoy, the event a payload copy of the relation names beside a cleartext one.
    let decoyPath: String
    /// The homeserver's answer to the fetch: the target encrypted at index 0.
    let targetJSON: String
    /// The reply's clear content as JSON text: the ciphertext at index 1, with the cleartext `m.relates_to` when the
    /// placement has one.
    let replyContent: String
    /// The session as this device holds it.
    let held: MegolmInboundState
    /// Alice's identity key, which the held copy names as its creator's.
    let creatorCurve: Curve25519PublicKey
    /// Alice's signing key, which the held copy claims.
    let creatorSigning: Ed25519PublicKey

    /// The room, with the reply carrying its relation as `relation` says.
    init(relation: ReplyRelationPlacement) throws {
        room = try RoomId("!sealed:fabric.test")
        target = try EventId("$target:fabric.test")
        reply = try EventId("$reply:fabric.test")
        targetPath = "/_matrix/client/v3/rooms/\(room.rawValue)/event/\(target.rawValue)"
        let decoy = try EventId("$decoy:fabric.test")
        decoyPath = "/_matrix/client/v3/rooms/\(room.rawValue)/event/\(decoy.rawValue)"
        let outbound = try Megolm.newOutbound()
        held = Megolm.inbound(fromOutbound: outbound)
        let secrets = try OlmAccountSecrets.generate()
        creatorCurve = secrets.identityKey.publicKey
        creatorSigning = secrets.signingKey.publicKey
        let inReplyTo: JSONValue = ["m.in_reply_to": ["event_id": .string(target.rawValue)]]
        let toDecoy: JSONValue = ["m.in_reply_to": ["event_id": .string(decoy.rawValue)]]
        let first = try Megolm.encrypt(outbound, Self.payload(["msgtype": "m.text", "body": .string(Self.targetBody)], in: room).encoded())
        let replyBody: JSONValue =
            switch relation {
            case .clearOnly: ["msgtype": "m.text", "body": .string(Self.replyBody)]
            case .clearAndPayload: ["msgtype": "m.text", "body": .string(Self.replyBody), "m.relates_to": toDecoy]
            case .payloadOnly: ["msgtype": "m.text", "body": .string(Self.replyBody), "m.relates_to": inReplyTo]
            }
        let clearRelation: JSONValue? =
            switch relation {
            case .clearOnly, .clearAndPayload: inReplyTo
            case .payloadOnly: nil
            }
        let second = try Megolm.encrypt(first.successor, Self.payload(replyBody, in: room).encoded())
        let session = try FabricCore.MegolmSessionId(outbound.sessionId.value)
        let targetContent = try Self.clearContent(first.message, session: session, relation: nil)
        replyContent = String(
            decoding: try Self.clearContent(second.message, session: session, relation: clearRelation).encoded(),
            as: UTF8.self)
        let targetEvent: JSONValue = .object(
            JSONObject(members: [
                JSONObject.Member(key: "event_id", value: .string(target.rawValue)),
                JSONObject.Member(key: "room_id", value: room.jsonValue()),
                JSONObject.Member(key: "sender", value: .string(AppScene.alice.rawValue)),
                JSONObject.Member(key: "type", value: "m.room.encrypted"),
                JSONObject.Member(key: "origin_server_ts", value: .number(JSONNumber(Int64(1_700_000_100_000)))),
                JSONObject.Member(key: "content", value: targetContent),
            ]))
        targetJSON = String(decoding: targetEvent.encoded(), as: UTF8.self)
    }

    /// Joins the encrypted room, merges the reply at its live end, then restores Alice's session from the key backup
    /// and decrypts the reply with it, as an earlier owner of `account` would have before the app launches.
    func place(in scene: AppScene, account: AccountKey) async throws {
        let encryption = SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        try await scene.join([SceneRoom(room: room, name: "Sealed", state: [encryption])], in: account)
        try await scene.sync(
            [SceneMessage(room: room, id: reply.rawValue, type: "m.room.encrypted", content: replyContent, timestamp: 1_700_000_200_000)], in: account)
        let decryption = DecryptionService(
            device: OwnDevice(user: AppScene.me, device: try DeviceId("APPROLEDEV"), account: account), creator: IntentCreator(kinds: IntentKindRegistry()),
            sources: DecryptionSources(
                events: StoredEncryptedEvents(), membership: HistoryVisibilityMembership(account: AppScene.me), relevance: LedgerRelevance(),
                backup: KeyBackupStatus()))
        let room = self.room
        let reply = self.reply
        let held = self.held
        let curve = creatorCurve
        let signing = creatorSigning
        let version = try BackupVersion("1")
        try await scene.writeAsOwner(of: account, projections: true) { txn throws(StoreFailure) in
            let sender = InboundSender(curve: curve, user: try txn.intern(AppScene.alice), claimedEd25519: signing)
            _ = try decryption.deliver(
                [InboundCopy(state: held, room: try txn.intern(room), sender: sender, provenance: .backup(version), sharedHistory: .notShared)], in: &txn)
            guard case .interned(let stored) = try txn.lookup(reply) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the reply is not stored"))
            }
            let events = try StoredEncryptedEvents().encryptedEvents([stored.nid], in: txn).map(\.event)
            let summary = try decryption.decryptRoomEvents(events, room: room, prepared: .none, in: &txn)
            guard summary.decrypted == 1 else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the reply did not decrypt"))
            }
        }
    }

    /// The decrypted payload of a message of `room` with `content`.
    private static func payload(_ content: JSONValue, in room: RoomId) -> JSONValue {
        ["type": "m.room.message", "content": content, "room_id": room.jsonValue()]
    }

    /// The clear `content` of an event carrying `message` of `session`, with `relation` as its `m.relates_to` when
    /// given.
    private static func clearContent(_ message: MegolmMessage, session: FabricCore.MegolmSessionId, relation: JSONValue?) throws -> JSONValue {
        let encrypted = EncryptedEventContent(payload: .megolm(MegolmCiphertext(ciphertext: message.base64, sessionId: session)))
        guard case .object(let fields) = encrypted.jsonValue() else {
            throw EncryptedReplySetupError.contentNotAnObject
        }
        return .object(JSONObject(members: fields.members + (relation.map { [JSONObject.Member(key: "m.relates_to", value: $0)] } ?? [])))
    }
}

/// Why the encrypted room could not be built.
private enum EncryptedReplySetupError: Error {
    /// The encrypted content did not encode as a JSON object.
    case contentNotAnObject
}
