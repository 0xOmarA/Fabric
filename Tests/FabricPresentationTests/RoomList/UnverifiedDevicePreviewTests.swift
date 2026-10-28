import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The room-list preview of a message from a device its owner has not cross-signed (owner decision 16, answer 5;
/// EI 1.23; CR-W7-22): the row says the sender sent a message from an unverified device and never shows the text,
/// while a clear message keeps its text. The message is decrypted by EI's own service in the commit that places it.
@MainActor
@Suite(.scratchDirectory)
struct UnverifiedDevicePreviewTests {
    /// The encrypted conversation.
    static let secret = try! RoomId("!secret:example.org")
    /// A clear conversation.
    static let open = try! RoomId("!open:example.org")

    /// Alice's message from a device no one cross-signed reads "Alice sent a message from an unverified device" in the
    /// list, without its text; the clear room's preview is its text.
    @Test func unverifiedDeviceMessageIsNotPreviewedInTheRoomList() async throws {
        // Arrange
        let store = try await PresentationStore.composed()
        let encryption =
            #"{"event_id":"$encryption","type":"m.room.encryption","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"algorithm":"m.megolm.v1.aes-sha2"}}"#
        let visibility =
            #"{"event_id":"$visibility","type":"m.room.history_visibility","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"history_visibility":"shared"}}"#
        try await store.join(Self.secret, name: "Secret", members: [PresentationStore.alice], state: [encryption, visibility])
        try await store.join(Self.open, name: "Open", members: [PresentationStore.alice])
        try await store.sync([TestMessage("$clear", in: Self.open, body: "plain words", at: 1_700_000_050_000)])
        let secrets = try OlmAccountSecrets.generate()
        let session = try Megolm.newOutbound()
        try await store.deliver(
            session, in: Self.secret, creator: PresentationStore.alice,
            evidence: .pendingDevice(curve25519: secrets.identityKey.publicKey, claimedEd25519: secrets.signingKey.publicKey), secrets: secrets)

        // Act
        try await store.placeEncrypted("$hidden", body: "secret plans", from: PresentationStore.alice, in: Self.secret, session: session)
        let previews = try await Self.previews(of: store)

        // Assert
        #expect(previews[Self.secret] == .fromUnverifiedDevice(UserText("Alice")))
        #expect(previews[Self.open] == .text(UserText("plain words")))
        await store.release()
    }

    /// The previews of the room list's first page by room.
    static func previews(of store: PresentationStore) async throws -> [RoomId: RoomPreview] {
        let frames = TestFrames()
        let model = RoomListModel(
            own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames, freshness: FreshnessBoard(),
            locale: Locale(identifier: "en_US_POSIX"))
        await frames.run { model.statistics.applications == 1 }
        var previews: [RoomId: RoomPreview] = [:]
        for item in model.content.items {
            previews[item.id] = item.preview
        }
        return previews
    }
}

/// Encrypted messages decrypted by EI's own service in the commit that places them.
extension PresentationStore {
    /// EI's ingest over the production sources; nothing it decrypts here creates an intent.
    var crypto: CryptoIngest {
        CryptoIngest(
            device: Self.own, creator: IntentCreator(kinds: IntentKindRegistry()),
            sources: DecryptionSources(
                events: StoredEncryptedEvents(), membership: HistoryVisibilityMembership(account: Self.me), relevance: LedgerRelevance(),
                backup: NoKeyBackup()))
    }

    /// Stores the inbound copy of `session` created by `creator`'s device with `evidence`, as a room key delivers it.
    func deliver(_ session: MegolmOutboundState, in room: RoomId, creator: UserId, evidence: SenderEvidence, secrets: OlmAccountSecrets) async throws {
        let state = try Megolm.inbound(importing: try Megolm.export(Megolm.inbound(fromOutbound: session), at: MessageIndex(0)))
        let decryption = crypto.decryption
        try await write { txn throws(StoreFailure) in
            let sender = InboundSender(curve: secrets.identityKey.publicKey, user: try txn.intern(creator), claimedEd25519: secrets.signingKey.publicKey)
            _ = try decryption.deliver(
                [InboundCopy(state: state, room: try txn.intern(room), sender: sender, provenance: .direct(evidence), sharedHistory: .notShared)], in: &txn)
        }
    }

    /// Places a text message `body` from `sender`, encrypted with `session` at its first index, at the live end of
    /// `room` in one live sync commit that also decrypts it.
    func placeEncrypted(_ id: String, body: String, from sender: UserId, in room: RoomId, session: MegolmOutboundState) async throws {
        let payload: JSONValue = ["type": "m.room.message", "content": ["msgtype": "m.text", "body": .string(body)], "room_id": room.jsonValue()]
        let encryption = try Megolm.encrypt(session, payload.encoded())
        let sessionId = try FabricCore.MegolmSessionId(session.sessionId.value)
        let content =
            #"{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"\#(encryption.message.base64)","session_id":"\#(sessionId.rawValue)"}"#
        let event = try TestMessage(id, in: room, from: sender, type: "m.room.encrypted", extra: "", content: content, at: 1_700_000_100_000).batchEvent()
        let batch = try ServerOrderedBatch(room: room, events: [event], arrival: .liveSync, edges: .sync(Self.edges))
        let ingest = crypto
        let origin = CommitOrigin.syncBatch(
            TraceID.random(), .incremental(.unobserved), .final(index: 0), position: try SyncPositionDigest(bytes: Array(repeating: 7, count: 32)))
        let eventId = try EventId(id)
        _ = try await writer.write(origin, context: Self.context) { txn throws(StoreFailure) in
            try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                let evidence = ContinuityEvidence.ofSync(Self.edges, eventCount: 1, liveEnd: try TimelineMerge.liveEnd(of: room, in: txn))
                guard case .applied = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn),
                    case .interned(let reference) = try txn.lookup(eventId)
                else {
                    throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the event was not placed"))
                }
                let refs = try StoredEncryptedEvents().encryptedEvents([reference.nid], in: txn).map(\.event)
                _ = try ingest.decryptRoomEvents(refs, room: room, prepared: .none, in: &txn)
            }
        }
    }
}
