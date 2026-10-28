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

    /// An open list follows its latest message's authenticity without any other change to the room: Alice's message
    /// waits undecryptable, then her session arrives from a device whose list the store does not hold yet and the
    /// message decrypts in that commit, which changes the room's summary, and the row says she sent a message from an
    /// unverified device; then her device list arrives, which changes only trust (no summary), and the row shows the
    /// text, her device now listed by an owner with no cross-signing identity.
    @Test func openListFollowsALaterDecryptionAndALaterDeviceList() async throws {
        // Arrange
        let store = try await PresentationStore.composed()
        try await store.join(Self.secret, name: "Secret", members: [PresentationStore.alice], state: Self.encryptedState)
        let secrets = try OlmAccountSecrets.generate()
        let session = try Megolm.newOutbound()
        try await store.placeEncrypted("$hidden", body: "secret plans", from: PresentationStore.alice, in: Self.secret, session: session)
        try await store.write { txn throws(StoreFailure) in
            _ = try TrackedUserStore.track(PresentationStore.alice, nid: try txn.intern(PresentationStore.alice), in: &txn)
        }
        let frames = TestFrames()
        let model = RoomListModel(
            own: PresentationStore.own, reader: store.readers, feed: store.feed, scheduler: frames, freshness: FreshnessBoard(),
            locale: Locale(identifier: "en_US_POSIX"))
        await frames.run { model.statistics.applications == 1 }
        let waiting = model.content.items.first?.preview
        let listened = store.feed.subscribe(RoomListDefinition(own: PresentationStore.own).interest)

        // Act
        try await store.deliver(
            session, in: Self.secret, creator: PresentationStore.alice,
            evidence: .pendingDevice(curve25519: secrets.identityKey.publicKey, claimedEd25519: secrets.signingKey.publicKey), secrets: secrets)
        let decryptionRecords = listened.drain()
        try #require(!decryptionRecords.isEmpty)
        await frames.run { model.statistics.applications == 2 }
        let decrypted = model.content.items.first?.preview
        try await store.applyDeviceList(of: PresentationStore.alice, device: try DeviceId("ALICEPHONE"), secrets: secrets)
        let listRecords = listened.drain()
        try #require(!listRecords.isEmpty, "the device list's commit reached no listener of the room list")
        await frames.run { model.statistics.applications == 3 }
        let listed = model.content.items.first?.preview

        // Assert
        #expect(waiting == .undecryptable)
        #expect(decryptionRecords.contains { $0.changes.kinds.contains(.summary) })
        #expect(decrypted == .fromUnverifiedDevice(UserText("Alice")))
        #expect(listRecords.allSatisfy { !$0.changes.kinds.contains(.summary) })
        #expect(listed == .text(UserText("secret plans")))
        await store.release()
    }

    /// The encrypted room's state: Megolm, history shared.
    static let encryptedState = [
        #"{"event_id":"$encryption","type":"m.room.encryption","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"algorithm":"m.megolm.v1.aes-sha2"}}"#,
        #"{"event_id":"$visibility","type":"m.room.history_visibility","state_key":"","sender":"@alice:example.org","origin_server_ts":1700000000000,"content":{"history_visibility":"shared"}}"#,
    ]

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

    /// Applies a `/keys/query` answer listing `device` of `user` with the keys of `secrets` and no cross-signing keys,
    /// as the device query's recording transaction does (EI 1.14): pending sender evidence of `user`'s sessions is
    /// upgraded to the device.
    func applyDeviceList(of user: UserId, device: DeviceId, secrets: OlmAccountSecrets) async throws {
        let keys = try KeySigning.deviceKeys(of: secrets, for: OwnDevice(user: user, device: device, account: Self.account))
        let listed = JSONObject(members: [JSONObject.Member(key: JSONKey(device.rawValue), value: keys)])
        let body: JSONValue = ["device_keys": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(user.rawValue), value: .object(listed))]))]
        let result = try DeviceKeysQueryResult(json: try JSONDocument.parse(body.encoded()).root)
        try await write { txn throws(StoreFailure) in
            _ = try DeviceQueryApplication.apply(result, to: try TrackedUserStore.pendingQueries(limit: 10, in: txn), validation: .never, in: &txn)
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
