import FabricAPI
package import FabricCore
import FabricCrypto
package import FabricJSON
import Foundation

/// Where an in-process peer's requests go: a `MemoryHomeserver` (with a `ServerModel`, so they are answered by its
/// routes), or any adapter that carries a `ServerRequest` to a real server and back, such as the interop tests' tuwunel
/// tenant.
package protocol PeerConnection: Sendable {
    /// Sends `request` and returns what came back.
    func exchange(_ request: ServerRequest) async -> ServerReply
}

extension MemoryHomeserver: PeerConnection {}

/// A Matrix device in the test process on FabricCrypto: the counterpart of a client under test in end-to-end
/// encrypted rooms, with no process, no Python and no real time (docs/TESTING.md 2, "Servers"; ES 1.13).
///
/// It keeps an Olm account (identity and signing keys, signed one-time and fallback keys it uploads), one outbound
/// Megolm session per room (`rotate` starts a new one before the next send), and shares each session's key over Olm
/// to every device of the room's joined members that lacks it: it queries their device keys, checks each one's
/// self-signature, claims a one-time key for a device it has no Olm session with, checks that key's signature, and sends
/// the `m.room_key` payloads (sender, recipient and both Ed25519 keys, as `olm_payload.yaml` says) in one
/// `m.room.encrypted` to-device request. A `sync` runs one `/sync` with `timeout=0` and handles what it brings in
/// order: to-device messages (Olm pre-key and normal messages, room keys), device-list changes, invites and
/// memberships, then each room's events, decrypting Megolm events with the sessions it holds; an event whose key has
/// not arrived waits and is decrypted when the key comes. It keeps its one-time keys at the target `uploadKeys` set.
/// An event's `m.relates_to` travels in the cleartext of its `m.room.encrypted` content, never in the payload. A send
/// with `.held` goes out in a session whose key no device gets until `shareHeldRoomKeys(in:)`, so a test makes an event
/// whose key arrives after it.
///
/// It publishes cross-signing identities (`publishCrossSigning`, a new one replacing the last: an identity reset) and
/// runs SAS verification (`m.sas.v1` by to-device, `PeerVerification.swift`) in either role: it requests or answers a
/// request, and starts or accepts the other device's start; it agrees on `curve25519-hkdf-sha256` and the v2 MAC only,
/// and MACs its device key and its published master key, so the other device can verify both.
///
/// Every step is counted (`PeerCounts`), so a test asserts exact numbers: sessions made, keys shared, held and
/// received, one-time keys claimed, events decrypted, failures, replays and verification messages. The peer writes the
/// wire from the specification by member name, never through Fabric's content models, so it stays an independent
/// counterpart of them.
///
/// Calls are meant to be made one at a time, as a client does; concurrent calls interleave at request boundaries.
///
/// ```swift
/// let alice = try InProcessPeer(connection: server, account: try model.registerUser("alice"))
/// let bob = try InProcessPeer(connection: server, account: try model.registerUser("bob"))
/// try await alice.uploadKeys(oneTimeKeys: 5)
/// try await bob.uploadKeys(oneTimeKeys: 5)
/// let room = try await alice.createRoom(inviting: [bob.userId])
/// try await bob.sync()
/// try await bob.join(room)
/// try await alice.sync()
/// try await alice.send(text: "hello", in: room)
/// try await bob.sync()
/// await bob.counts.decrypted   // 1
/// ```
package actor InProcessPeer {
    /// The peer's user.
    package nonisolated let userId: UserId
    /// The peer's device.
    package nonisolated let deviceId: DeviceId
    /// Where requests go.
    private let connection: any PeerConnection
    /// The device's token.
    private let accessToken: AccessToken
    /// The Olm account.
    private let account: OlmAccountSecrets
    /// The counts so far; the verification extension counts its messages too.
    package internal(set) var counts = PeerCounts()
    /// The `next_batch` of the last sync.
    private var since: String?
    /// Transactions sent so far, for transaction IDs.
    private var transactions = 0
    /// One-time keys made so far, for key IDs.
    private var keysMade = 0
    /// How many one-time keys the server should hold; 0 until `uploadKeys`.
    private var oneTimeKeyTarget = 0
    /// Private keys of published one-time keys not yet used, by public key.
    private var oneTimeKeys: [Curve25519PublicKey: Curve25519PrivateKey] = [:]
    /// The private key of the published fallback key.
    private var fallbackKey: Curve25519PrivateKey?
    /// Rooms by ID.
    private var rooms: [String: PeerRoom] = [:]
    /// Rooms the peer was invited to and has not joined, in order.
    private var pendingInvites: [String] = []
    /// Known devices by user and device ID, with checked keys.
    var devices: [String: [String: PeerDevice]] = [:]
    /// Users whose device list must be queried again.
    var staleUsers: Set<String> = []
    /// Other users' master keys (unpadded Base64) as the last `/keys/query` of each answered them; a user without one
    /// is absent.
    var masterKeys: [String: String] = [:]
    /// The SAS flows the peer took part in, in the order they began.
    var verificationFlows: [PeerSasFlow] = []
    /// The master key of the cross-signing identity the peer published last, unpadded Base64; absent before the first
    /// `publishCrossSigning`. The peer MACs it in SAS verification.
    package private(set) var masterKey: String?
    /// Olm sessions by the peer device's Curve25519 key, newest first.
    private var olmSessions: [String: [OlmSessionState]] = [:]
    /// Inbound Megolm sessions by session ID.
    private var inbound: [String: PeerInboundSession] = [:]
    /// Event IDs of each decrypted (session, index), for replay detection.
    private var decryptedIndices: [MessageSlot: String] = [:]
    /// Each room's events as the peer saw them, by room.
    private var timelines: [String: [PeerMessage]] = [:]
    /// Encrypted events waiting for their session.
    private var waiting: [WaitingEvent] = []
    /// Advanced ratchets, an optimisation of Megolm decryption.
    private let ratchets = MegolmRatchetCache()

    /// A peer for `account` of a server model, sending to `connection`.
    package init(connection: any PeerConnection, account: ModelAccount) throws(PeerError) {
        try self.init(
            connection: connection,
            credentials: PeerCredentials(userId: account.userId, deviceId: account.deviceId, accessToken: account.accessToken))
    }

    /// A peer acting as `credentials` on `connection`, with a new Olm account.
    package init(connection: any PeerConnection, credentials: PeerCredentials) throws(PeerError) {
        userId = credentials.userId
        deviceId = credentials.deviceId
        accessToken = credentials.accessToken
        self.connection = connection
        do {
            account = try OlmAccountSecrets.generate()
        } catch {
            throw .crypto("identity keys: \(error)")
        }
    }

    /// A copy of `state`'s device talking to `connection` from its first `/sync`, with its counts at zero.
    private init(state: ForkedPeerState, connection: any PeerConnection) {
        userId = state.userId
        deviceId = state.deviceId
        accessToken = state.accessToken
        account = state.account
        self.connection = connection
        transactions = state.transactions
        keysMade = state.keysMade
        oneTimeKeyTarget = state.oneTimeKeyTarget
        oneTimeKeys = state.oneTimeKeys
        fallbackKey = state.fallbackKey
        rooms = state.rooms
        pendingInvites = state.pendingInvites
        devices = state.devices
        staleUsers = state.staleUsers
        masterKeys = state.masterKeys
        verificationFlows = state.verificationFlows
        masterKey = state.masterKey
        olmSessions = state.olmSessions
        inbound = state.inbound
        decryptedIndices = state.decryptedIndices
        timelines = state.timelines
        waiting = state.waiting
    }

    /// A copy of this device as it is now, talking to `connection` from its first `/sync`: the same Olm account,
    /// unused one-time and fallback keys, Olm and Megolm sessions, rooms, timelines, known devices and master keys, its
    /// published master key and its verification flows, with its counts at zero. A crash matrix keeps the peer its seed
    /// made and forks it for every case it judges, so each case's peer starts from the seed's keys and sessions (which a
    /// case's decryptions use up and advance) instead of from what an earlier case left, and its counts are that case's
    /// alone.
    package func fork(over connection: any PeerConnection) -> InProcessPeer {
        InProcessPeer(
            state: ForkedPeerState(
                userId: userId, deviceId: deviceId, accessToken: accessToken, account: account, transactions: transactions,
                keysMade: keysMade, oneTimeKeyTarget: oneTimeKeyTarget, oneTimeKeys: oneTimeKeys, fallbackKey: fallbackKey,
                rooms: rooms, pendingInvites: pendingInvites, devices: devices, staleUsers: staleUsers, masterKeys: masterKeys,
                verificationFlows: verificationFlows, masterKey: masterKey, olmSessions: olmSessions, inbound: inbound,
                decryptedIndices: decryptedIndices, timelines: timelines, waiting: waiting),
            connection: connection)
    }

    /// The device's Curve25519 identity key, unpadded Base64.
    package nonisolated var identityKey: String {
        account.identityKey.publicKey.base64
    }

    /// The device's Ed25519 signing key, unpadded Base64.
    package nonisolated var signingKey: String {
        account.signingKey.publicKey.base64
    }

    /// The events of `room` the peer has seen, in order.
    package func messages(in room: RoomId) -> [PeerMessage] {
        timelines[room.rawValue] ?? []
    }

    /// Rooms the peer was invited to and has not joined.
    package var invites: [RoomId] {
        pendingInvites.compactMap { try? RoomId($0) }
    }

    /// The inbound Megolm sessions the peer holds, its own included.
    package var inboundSessionCount: Int {
        inbound.count
    }

    // MARK: Keys

    /// Uploads the signed device keys, `oneTimeKeys` signed one-time keys and, when `fallback`, a signed fallback key;
    /// later syncs top the one-time keys up to `oneTimeKeys`.
    package func uploadKeys(oneTimeKeys count: Int = 10, fallback: Bool = true) async throws(PeerError) {
        oneTimeKeyTarget = max(count, 0)
        var body = [ModelMember("device_keys", try signedDeviceKeys())]
        body.append(ModelMember("one_time_keys", try newOneTimeKeys(count)))
        if fallback {
            let key = try generateKey()
            fallbackKey = key
            keysMade &+= 1
            let id = "signed_curve25519:" + Self.keyId(keysMade)
            let unsigned: JSONValue = .members([ModelMember("fallback", true), ModelMember("key", .string(key.publicKey.base64))])
            body.append(ModelMember("fallback_keys", .members([ModelMember(id, try signed(unsigned))])))
        }
        _ = try await call(.post, "keys/upload", body: .members(body))
    }

    // MARK: Cross-signing

    /// Publishes a new cross-signing identity of the peer's user, as a client's bootstrap does (spec
    /// `client-server-api` "Cross-signing"): a master key, and a self-signing and a user-signing key each signed by it,
    /// uploaded with the password stage of user-interactive auth (a user who already has an identity replaces it only
    /// after that stage); then this device's keys signed by the new self-signing key. Returns the self-signing key's
    /// public key, unpadded Base64; `masterKey` is the new master key from then on, the one the peer MACs in SAS. The
    /// device's keys must be uploaded first.
    @discardableResult
    package func publishCrossSigning() async throws(PeerError) -> String {
        let master = try generateSigningKey()
        let selfSigning = try generateSigningKey()
        let userSigning = try generateSigningKey()
        let masterId = "ed25519:" + master.publicKey.base64
        let auth: JSONValue = .members([
            ModelMember("type", "m.login.password"),
            ModelMember("identifier", .members([ModelMember("type", "m.id.user"), ModelMember("user", .string(userId.rawValue))])),
            ModelMember("password", "peer-password"),
        ])
        _ = try await call(
            .post, "keys/device_signing/upload",
            body: .members([
                ModelMember("auth", auth), ModelMember("master_key", crossSigningKey("master", master)),
                ModelMember("self_signing_key", try signed(crossSigningKey("self_signing", selfSigning), by: master, as: masterId)),
                ModelMember("user_signing_key", try signed(crossSigningKey("user_signing", userSigning), by: master, as: masterId)),
            ]))
        masterKey = master.publicKey.base64
        let device = try signed(try signedDeviceKeys(), by: selfSigning, as: "ed25519:" + selfSigning.publicKey.base64)
        _ = try await call(
            .post, "keys/signatures/upload",
            body: .members([ModelMember(userId.rawValue, .members([ModelMember(deviceId.rawValue, device)]))]))
        return selfSigning.publicKey.base64
    }

    /// Sends `content` as an unencrypted to-device message of `type` to `user`'s `device` (verification requests and
    /// cancellations, which the spec sends in the clear).
    package func sendToDevice(type: String, content: JSONValue, to user: UserId, device: DeviceId) async throws(PeerError) {
        let messages: JSONValue = .members([ModelMember(user.rawValue, .members([ModelMember(device.rawValue, content)]))])
        _ = try await call(.put, "sendToDevice/\(Self.segment(type))/\(nextTransaction())", body: .members([ModelMember("messages", messages)]))
    }

    /// The unsigned cross-signing key object of `usage` for `key`.
    private func crossSigningKey(_ usage: String, _ key: Ed25519PrivateKey) -> JSONValue {
        let publicKey = key.publicKey.base64
        return .members([
            ModelMember("keys", .members([ModelMember("ed25519:" + publicKey, .string(publicKey))])),
            ModelMember("usage", .array([.string(usage)])), ModelMember("user_id", .string(userId.rawValue)),
        ])
    }

    /// `object` with a signature of the peer's user by `key` under the key ID `keyId` over its canonical JSON (without
    /// `signatures` and `unsigned`) added to the ones it carries.
    private func signed(_ object: JSONValue, by key: Ed25519PrivateKey, as keyId: String) throws(PeerError) -> JSONValue {
        let signature: Ed25519Signature
        do {
            signature = try key.sign(try CanonicalJSON.encode(object.removing(["signatures", "unsigned"])))
        } catch {
            throw .crypto("signing: \(error)")
        }
        var own = object.field("signatures")?.field(userId.rawValue)?.objectMembers ?? []
        own.append(JSONObject.Member(key: JSONKey(keyId), value: .string(signature.base64)))
        var users = (object.field("signatures")?.objectMembers ?? []).filter { $0.key.rawValue != userId.rawValue }
        users.append(JSONObject.Member(key: JSONKey(userId.rawValue), value: .object(JSONObject(members: own))))
        return object.setting("signatures", to: .object(JSONObject(members: users)))
    }

    /// A new Ed25519 key.
    private func generateSigningKey() throws(PeerError) -> Ed25519PrivateKey {
        do {
            return try Ed25519PrivateKey.generate()
        } catch {
            throw .crypto("ed25519: \(error)")
        }
    }

    // MARK: Rooms

    /// Creates a private room inviting `invitees`, encrypted with Megolm when `encrypted`.
    package func createRoom(inviting invitees: [UserId] = [], encrypted: Bool = true) async throws(PeerError) -> RoomId {
        var body = [
            ModelMember("preset", "private_chat"),
            ModelMember("invite", .array(invitees.map { .string($0.rawValue) })),
        ]
        if encrypted {
            body.append(
                ModelMember(
                    "initial_state",
                    [
                        .members([
                            ModelMember("type", "m.room.encryption"), ModelMember("state_key", ""),
                            ModelMember("content", .members([ModelMember("algorithm", "m.megolm.v1.aes-sha2")])),
                        ])
                    ]))
        }
        let answer = try await call(.post, "createRoom", body: .members(body))
        guard let id = answer.field("room_id")?.textValue, let room = try? RoomId(id) else {
            throw .malformedAnswer("createRoom without room_id")
        }
        var record = PeerRoom(encrypted: encrypted)
        record.memberships[userId.rawValue] = "join"
        for invitee in invitees {
            record.memberships[invitee.rawValue] = "invite"
        }
        rooms[id] = record
        return room
    }

    /// Joins `room`.
    package func join(_ room: RoomId) async throws(PeerError) {
        _ = try await call(.post, "rooms/\(Self.segment(room.rawValue))/join", body: .members([]))
        rooms[room.rawValue, default: PeerRoom(encrypted: false)].memberships[userId.rawValue] = "join"
        pendingInvites.removeAll { $0 == room.rawValue }
    }

    /// Invites `user` to `room`.
    package func invite(_ user: UserId, to room: RoomId) async throws(PeerError) {
        _ = try await call(
            .post, "rooms/\(Self.segment(room.rawValue))/invite", body: .members([ModelMember("user_id", .string(user.rawValue))]))
        rooms[room.rawValue, default: PeerRoom(encrypted: false)].memberships[user.rawValue] = "invite"
    }

    /// Ends the room's outbound Megolm session: the next send starts a new one and shares its key (or holds it, for a
    /// `.held` send). A held session's key stays held until `shareHeldRoomKeys(in:)`.
    package func rotate(_ room: RoomId) {
        rooms[room.rawValue]?.outbound = nil
    }

    /// Sends an `m.text` message with `body` to `room`, its room key delivered as `roomKey` says.
    @discardableResult
    package func send(text body: String, in room: RoomId, roomKey: PeerRoomKeyDelivery = .beforeSending) async throws(PeerError) -> EventId {
        try await send(
            .members([ModelMember("body", .string(body)), ModelMember("msgtype", "m.text")]), type: "m.room.message",
            in: room, roomKey: roomKey)
    }

    /// Sends an event of `type` with `content` to `room`: Megolm-encrypted in an encrypted room, after sharing the
    /// session's key with every joined device that lacks it, or, with `.held`, in a session whose key waits for
    /// `shareHeldRoomKeys(in:)` (`PeerRoomKeyDelivery`). An encrypted event carries the content's `m.relates_to` in its
    /// cleartext and not in the encrypted payload, as the spec's "Forming relationships between events" has clients
    /// send relations (a thread reply stays visible to the server and to a client's thread placement before
    /// decryption, and a client aggregates a reaction it cannot decrypt yet). `.held` in a room that is not encrypted is
    /// `notEncrypted`.
    @discardableResult
    package func send(_ content: JSONValue, type: String, in room: RoomId, roomKey: PeerRoomKeyDelivery = .beforeSending)
        async throws(PeerError) -> EventId
    {
        guard let record = rooms[room.rawValue] else {
            throw .unknownRoom
        }
        var eventType = type
        var wire = content
        if case .held = roomKey, !record.encrypted {
            throw .notEncrypted
        }
        if record.encrypted {
            let session: MegolmOutboundState
            switch roomKey {
            case .beforeSending: session = try await shareRoomKey(room.rawValue)
            case .held: session = try holdRoomKey(room.rawValue)
            }
            let relation = content.field("m.relates_to")
            let plaintext: JSONValue = .members([
                ModelMember("content", content.removing(["m.relates_to"])), ModelMember("room_id", .string(room.rawValue)),
                ModelMember("type", .string(type)),
            ])
            let encryption: MegolmEncryption
            do {
                encryption = try Megolm.encrypt(session, plaintext.encoded())
            } catch {
                throw .crypto("megolm encrypt: \(error)")
            }
            rooms[room.rawValue]?.outbound?.session = encryption.successor
            counts.messagesEncrypted &+= 1
            eventType = "m.room.encrypted"
            wire = .members([
                ModelMember("algorithm", "m.megolm.v1.aes-sha2"), ModelMember("ciphertext", .string(encryption.message.base64)),
                ModelMember("device_id", .string(deviceId.rawValue)), ModelMember("sender_key", .string(identityKey)),
                ModelMember("session_id", .string(session.sessionId.value)),
            ])
            if let relation {
                wire = wire.setting("m.relates_to", to: relation)
            }
        }
        let answer = try await call(
            .put, "rooms/\(Self.segment(room.rawValue))/send/\(Self.segment(eventType))/\(nextTransaction())", body: wire)
        guard let id = answer.field("event_id")?.textValue, let event = try? EventId(id) else {
            throw .malformedAnswer("send without event_id")
        }
        return event
    }

    // MARK: Sync

    /// Runs one `/sync` (`timeout=0`) and handles what it brings; returns the counts after it. Verification messages
    /// are answered last, in the order they came, once the batch's device-list changes are known, so a key the
    /// answer needs is queried again when it changed.
    @discardableResult
    package func sync() async throws(PeerError) -> PeerCounts {
        var query = [QueryItem(name: "timeout", value: "0")]
        if let since {
            query.append(QueryItem(name: "since", value: since))
        }
        let answer = try await call(.get, "sync", query: query, body: nil)
        var verificationEvents: [JSONValue] = []
        for event in answer.field("to_device")?.field("events")?.arrayElements ?? [] {
            if event.field("type")?.textValue?.hasPrefix(Self.verificationPrefix) == true {
                verificationEvents.append(event)
            } else {
                receiveToDevice(event)
            }
        }
        for user in answer.field("device_lists")?.field("changed")?.arrayElements ?? [] {
            if let user = user.textValue {
                staleUsers.insert(user)
            }
        }
        let rooms = answer.field("rooms")
        for invite in rooms?.field("invite")?.objectMembers ?? [] where !pendingInvites.contains(invite.key.rawValue) {
            pendingInvites.append(invite.key.rawValue)
        }
        for joined in rooms?.field("join")?.objectMembers ?? [] {
            let state = joined.value.field("state")?.field("events")?.arrayElements ?? []
            let timeline = joined.value.field("timeline")?.field("events")?.arrayElements ?? []
            receiveRoom(joined.key.rawValue, events: state + timeline, timeline: timeline)
        }
        for left in rooms?.field("leave")?.objectMembers ?? [] {
            let timeline = left.value.field("timeline")?.field("events")?.arrayElements ?? []
            receiveRoom(left.key.rawValue, events: timeline, timeline: timeline)
        }
        retryWaiting()
        since = answer.field("next_batch")?.textValue ?? since
        let remaining = answer.field("device_one_time_keys_count")?.field("signed_curve25519")?.integerValue
        if let remaining, oneTimeKeyTarget > 0, Int(remaining) < oneTimeKeyTarget {
            let keys = try newOneTimeKeys(oneTimeKeyTarget &- Int(remaining))
            _ = try await call(.post, "keys/upload", body: .members([ModelMember("one_time_keys", keys)]))
        }
        for event in verificationEvents {
            try await receiveVerification(event)
        }
        return counts
    }

    // MARK: Sharing

    /// Shares `room`'s history with `invitee` as the spec's "Sharing room keys for past messages" describes it, but
    /// without its cross-signing check, as an older or non-conforming client sends it: the room's outbound session,
    /// exported at index 0 with the peer's claimed signing key, is the one entry of a bundle `{"room_keys": [...]}`, which
    /// is encrypted as an attachment (AES-CTR, SHA-256 over the ciphertext) and uploaded through the legacy direct upload;
    /// `m.room_key_bundle` `{room_id, file}` then goes over Olm to every device of `invitee`
    /// whose keys are self-signed, in one `sendToDevice`. Returns the upload's `content_uri`. A room with no outbound
    /// session yet (nothing sent) is `unknownRoom`.
    @discardableResult
    package func shareHistory(of room: RoomId, with invitee: UserId) async throws(PeerError) -> String {
        guard let outbound = rooms[room.rawValue]?.outbound, let copy = inbound[outbound.session.sessionId.value] else {
            throw .unknownRoom
        }
        let exported: String
        do {
            exported = try PeerSecrets.exportedKeyText(copy.session)
        } catch {
            throw .crypto("session export: \(error)")
        }
        let entry: JSONValue = .members([
            ModelMember("algorithm", "m.megolm.v1.aes-sha2"), ModelMember("room_id", .string(room.rawValue)),
            ModelMember("sender_claimed_keys", .members([ModelMember("ed25519", .string(signingKey))])),
            ModelMember("sender_key", .string(identityKey)), ModelMember("session_id", .string(outbound.session.sessionId.value)),
            ModelMember("session_key", .string(exported)),
        ])
        let plaintext = JSONValue.members([ModelMember("room_keys", .array([entry]))]).encoded()
        let ciphertext: [UInt8]
        let encryption: AttachmentEncryption
        do {
            var encryptor = try AttachmentEncryptor()
            ciphertext = try encryptor.encrypt(plaintext)
            encryption = encryptor.finish()
        } catch {
            throw .crypto("bundle attachment: \(error)")
        }
        let uri = try await upload(ciphertext)
        let file: JSONValue = .members([
            ModelMember("hashes", .members([ModelMember("sha256", .string(encryption.sha256Base64))])), ModelMember("iv", .string(encryption.ivBase64)),
            ModelMember(
                "key",
                .members([
                    ModelMember("alg", "A256CTR"), ModelMember("ext", .bool(true)), ModelMember("k", .string(PeerSecrets.jwkText(encryption.key))),
                    ModelMember("key_ops", ["encrypt", "decrypt"]), ModelMember("kty", "oct"),
                ])),
            ModelMember("url", .string(uri)), ModelMember("v", "v2"),
        ])
        try await queryDevices([invitee.rawValue])
        let targets = (devices[invitee.rawValue] ?? [:]).values.sorted { $0.deviceId < $1.deviceId }
        try await establishSessions(with: targets.filter { olmSessions[$0.identityKey] == nil })
        let notice: JSONValue = .members([ModelMember("file", file), ModelMember("room_id", .string(room.rawValue))])
        var messages: [ModelMember] = []
        for target in targets {
            guard let encrypted = try encryptOlm(type: "m.room_key_bundle", content: notice, to: target) else {
                continue
            }
            messages.append(ModelMember(target.deviceId, encrypted))
        }
        guard !messages.isEmpty else {
            return uri
        }
        let body: JSONValue = .members([ModelMember("messages", .members([ModelMember(invitee.rawValue, .members(messages))]))])
        _ = try await call(.put, "sendToDevice/m.room.encrypted/\(nextTransaction())", body: body)
        counts.bundlesSent &+= messages.count
        return uri
    }

    /// Uploads `bytes` through the legacy direct upload as this device: the request takes the path
    /// `MediaLocator.uploadDirect` renders (for an origin the connection, not the address, carries) and the bytes go in
    /// its body, never through a staged file. Returns the answer's `content_uri`.
    private func upload(_ bytes: [UInt8]) async throws(PeerError) -> String {
        let origin: HomeserverURL
        do {
            origin = try HomeserverURL(validating: "https://memory.invalid")
        } catch {
            throw .unrenderable("the upload's origin: \(error)")
        }
        let placeholder = StagedFile(url: URL(filePath: "/dev/null"), byteCount: UInt64(bytes.count))
        let endpoint = ServerRequest(MediaLocator(generation: .legacy).uploadDirect(placeholder, .serverChoice), scope: .anonymous(origin))
        let request = ServerRequest(endpoint.method, endpoint.path, query: endpoint.query, body: .bytes(bytes), caller: .bearer(accessToken))
        counts.requests &+= 1
        switch await connection.exchange(request) {
        case .failed(let fault):
            throw .transport(fault)
        case .refused:
            throw .cancelled
        case .answered(let answer):
            guard (200..<300).contains(answer.status), let uri = try? JSONDocument.parse(answer.body).root.decode(String.self, at: "content_uri") else {
                throw .refused(status: answer.status, errcode: nil)
            }
            return uri
        }
    }

    /// Shares the keys of the sessions `room`'s sends held back (`PeerRoomKeyDelivery.held`), each at the index of its
    /// first held message, with every device of the room's joined members but this one, one `sendToDevice` per session;
    /// the session sending now, if it was held, is shared from then on, so a later `.held` send starts another. Returns
    /// how many `m.room_key` payloads went out. A room the peer does not know is `unknownRoom`, one without a held
    /// session `noHeldRoomKey`.
    @discardableResult
    package func shareHeldRoomKeys(in room: RoomId) async throws(PeerError) -> Int {
        guard let record = rooms[room.rawValue] else {
            throw .unknownRoom
        }
        guard !record.heldKeys.isEmpty else {
            throw .noHeldRoomKey
        }
        let targets = try await joinedDevices(of: room.rawValue)
        var sent = 0
        for held in record.heldKeys {
            let shared = try await sendRoomKey(held, in: room.rawValue, to: targets)
            sent &+= shared.count
            if let outbound = rooms[room.rawValue]?.outbound, outbound.session.sessionId.value == held.sessionId.value {
                rooms[room.rawValue]?.outbound?.delivery = .shared
                rooms[room.rawValue]?.outbound?.sharedWith.formUnion(shared)
            }
        }
        rooms[room.rawValue]?.heldKeys = []
        return sent
    }

    /// The room's outbound session for a send whose key is shared: the current one when its key goes out as it sends,
    /// else (none yet, or one whose key is held) a new one; its key goes first to every joined device lacking it.
    private func shareRoomKey(_ room: String) async throws(PeerError) -> MegolmOutboundState {
        if rooms[room]?.outbound?.delivery != .shared {
            rooms[room]?.outbound = PeerOutbound(session: try newOutboundSession(in: room), delivery: .shared)
        }
        let joined = try await joinedDevices(of: room)
        guard let outbound = rooms[room]?.outbound else {
            throw .unknownRoom
        }
        let targets = joined.filter { !outbound.sharedWith.contains($0.reference) }
        guard !targets.isEmpty else {
            return outbound.session
        }
        let shared = try await sendRoomKey(outbound.session, in: room, to: targets)
        rooms[room]?.outbound?.sharedWith.formUnion(shared)
        return outbound.session
    }

    /// The room's outbound session for a send whose key is held: the current one when its key is held already, else a
    /// new one, kept at its first index in the room's held keys so `shareHeldRoomKeys(in:)` shares it from there. No
    /// device gets its key now.
    private func holdRoomKey(_ room: String) throws(PeerError) -> MegolmOutboundState {
        if let outbound = rooms[room]?.outbound, outbound.delivery == .held {
            return outbound.session
        }
        let session = try newOutboundSession(in: room)
        rooms[room]?.outbound = PeerOutbound(session: session, delivery: .held)
        rooms[room]?.heldKeys.append(session)
        counts.roomKeysHeld &+= 1
        return session
    }

    /// A new outbound Megolm session of `room`, with the peer's own inbound copy of it.
    private func newOutboundSession(in room: String) throws(PeerError) -> MegolmOutboundState {
        let session: MegolmOutboundState
        do {
            session = try Megolm.newOutbound()
        } catch {
            throw .crypto("megolm session: \(error)")
        }
        inbound[session.sessionId.value] = PeerInboundSession(session: Megolm.inbound(fromOutbound: session), senderKey: identityKey, room: room)
        counts.megolmSessionsCreated &+= 1
        return session
    }

    /// Every checked device of `room`'s joined members but this one, in user then device order, after querying the
    /// members the peer has no list of or whose list changed.
    private func joinedDevices(of room: String) async throws(PeerError) -> [PeerDevice] {
        let members = rooms[room]?.memberships.filter { $0.value == "join" }.map(\.key).sorted() ?? []
        let unknown = members.filter { devices[$0] == nil || staleUsers.contains($0) }
        if !unknown.isEmpty {
            try await queryDevices(unknown)
        }
        return members.flatMap { user in
            (devices[user] ?? [:]).values.sorted { $0.deviceId < $1.deviceId }
                .filter { !(user == userId.rawValue && $0.deviceId == deviceId.rawValue) }
        }
    }

    /// Sends the key of `session` at its current index as `m.room_key` over Olm to each of `targets` the peer has or
    /// can start an Olm session with, in one `sendToDevice`; returns the devices it went to.
    private func sendRoomKey(_ session: MegolmOutboundState, in room: String, to targets: [PeerDevice]) async throws(PeerError)
        -> [DeviceReference]
    {
        try await establishSessions(with: targets.filter { olmSessions[$0.identityKey] == nil })
        let sessionKey: String
        do {
            sessionKey = try PeerSecrets.sessionKeyText(session)
        } catch {
            throw .crypto("session key: \(error)")
        }
        let roomKey: JSONValue = .members([
            ModelMember("algorithm", "m.megolm.v1.aes-sha2"), ModelMember("room_id", .string(room)),
            ModelMember("session_id", .string(session.sessionId.value)),
            ModelMember("session_key", .string(sessionKey)),
        ])
        var messages: [String: [ModelMember]] = [:]
        var shared: [DeviceReference] = []
        for target in targets {
            guard let encrypted = try encryptOlm(type: "m.room_key", content: roomKey, to: target) else {
                continue
            }
            messages[target.userId, default: []].append(ModelMember(target.deviceId, encrypted))
            shared.append(target.reference)
        }
        guard !shared.isEmpty else {
            return []
        }
        let body: JSONValue = .members([
            ModelMember("messages", .members(messages.keys.sorted().map { ModelMember($0, .members(messages[$0] ?? [])) }))
        ])
        _ = try await call(.put, "sendToDevice/m.room.encrypted/\(nextTransaction())", body: body)
        counts.roomKeysSent &+= shared.count
        return shared
    }

    /// Queries the device keys of `users` and keeps the devices whose keys are self-signed, and each user's master key
    /// when the answer names one for that user with the `master` usage.
    func queryDevices(_ users: [String]) async throws(PeerError) {
        let body: JSONValue = .members([
            ModelMember("device_keys", .members(users.map { ModelMember($0, []) }))
        ])
        let answer = try await call(.post, "keys/query", body: body)
        for user in users {
            var known: [String: PeerDevice] = [:]
            for device in answer.field("device_keys")?.field(user)?.objectMembers ?? [] {
                guard let checked = PeerDevice(checking: device.value, user: user, device: device.key.rawValue) else {
                    counts.rejectedDevices &+= 1
                    continue
                }
                known[checked.deviceId] = checked
            }
            devices[user] = known
            masterKeys[user] = Self.masterKey(answer.field("master_keys")?.field(user), of: user)
            staleUsers.remove(user)
        }
    }

    /// The one Ed25519 key of `object`, a cross-signing key, when it belongs to `user` and has the `master` usage.
    private static func masterKey(_ object: JSONValue?, of user: String) -> String? {
        guard let object, object.field("user_id")?.textValue == user,
            object.field("usage")?.arrayElements?.contains(where: { $0.textValue == "master" }) == true,
            let keys = object.field("keys")?.objectMembers, keys.count == 1, let key = keys.first,
            key.key.rawValue == "ed25519:" + (key.value.textValue ?? "")
        else {
            return nil
        }
        return key.value.textValue
    }

    /// Claims a one-time key of each of `targets` and starts an Olm session with each whose key is signed by its
    /// device.
    private func establishSessions(with targets: [PeerDevice]) async throws(PeerError) {
        guard !targets.isEmpty else {
            return
        }
        var wanted: [String: [ModelMember]] = [:]
        for target in targets {
            wanted[target.userId, default: []].append(ModelMember(target.deviceId, "signed_curve25519"))
        }
        let body: JSONValue = .members([
            ModelMember("one_time_keys", .members(wanted.keys.sorted().map { ModelMember($0, .members(wanted[$0] ?? [])) }))
        ])
        let answer = try await call(.post, "keys/claim", body: body)
        for target in targets {
            guard let claimed = answer.field("one_time_keys")?.field(target.userId)?.field(target.deviceId)?.objectMembers?.first
            else {
                continue
            }
            counts.oneTimeKeysClaimed &+= 1
            guard let key = target.checkedOneTimeKey(claimed.value),
                let identity = try? Curve25519PublicKey(base64: target.identityKey)
            else {
                counts.rejectedDevices &+= 1
                continue
            }
            do {
                let session = try Olm.createOutbound(account, peerIdentity: identity, peerOneTimeKey: key)
                olmSessions[target.identityKey, default: []].insert(session, at: 0)
                counts.olmSessionsCreated &+= 1
            } catch {
                throw .crypto("olm outbound: \(error)")
            }
        }
    }

    /// The `m.room.encrypted` to-device content carrying an event of `type` with `content` to `target`; absent when
    /// the peer has no Olm session with it.
    private func encryptOlm(type: String, content: JSONValue, to target: PeerDevice) throws(PeerError) -> JSONValue? {
        guard let session = olmSessions[target.identityKey]?.first else {
            return nil
        }
        let payload: JSONValue = .members([
            ModelMember("content", content), ModelMember("keys", .members([ModelMember("ed25519", .string(signingKey))])),
            ModelMember("recipient", .string(target.userId)),
            ModelMember("recipient_keys", .members([ModelMember("ed25519", .string(target.signingKey))])),
            ModelMember("sender", .string(userId.rawValue)), ModelMember("sender_device", .string(deviceId.rawValue)),
            ModelMember("type", .string(type)),
        ])
        let encryption: OlmEncryption
        do {
            encryption = try Olm.encrypt(session, payload.encoded())
        } catch {
            throw .crypto("olm encrypt: \(error)")
        }
        olmSessions[target.identityKey]?[0] = encryption.successor
        return .members([
            ModelMember("algorithm", "m.olm.v1.curve25519-aes-sha2"),
            ModelMember(
                "ciphertext",
                .members([
                    ModelMember(
                        target.identityKey,
                        .members([
                            ModelMember("body", .string(encryption.message.base64)),
                            ModelMember("type", .int(encryption.message.type.wire)),
                        ]))
                ])),
            ModelMember("sender_key", .string(identityKey)),
        ])
    }

    // MARK: Receiving

    /// Handles one to-device event: an Olm message for this device, decrypted and, for `m.room_key`, kept.
    private func receiveToDevice(_ event: JSONValue) {
        guard event.field("type")?.textValue == "m.room.encrypted",
            let content = event.field("content"), content.field("algorithm")?.textValue == "m.olm.v1.curve25519-aes-sha2",
            let senderKey = content.field("sender_key")?.textValue,
            let mine = content.field("ciphertext")?.field(identityKey),
            let wireType = mine.field("type")?.integerValue, let body = mine.field("body")?.textValue,
            let type = try? OlmMessageType(wire: Int(wireType)), let ciphertext = try? OlmCiphertext(type: type, base64: body)
        else {
            counts.toDeviceIgnored &+= 1
            return
        }
        guard let plaintext = decryptOlm(ciphertext, from: senderKey), let payload = PeerSecrets.json(of: plaintext),
            payload.field("recipient")?.textValue == userId.rawValue,
            payload.field("recipient_keys")?.field("ed25519")?.textValue == signingKey,
            payload.field("sender")?.textValue == event.field("sender")?.textValue
        else {
            counts.toDeviceFailures &+= 1
            return
        }
        counts.toDeviceDecrypted &+= 1
        guard payload.field("type")?.textValue == "m.room_key", let key = payload.field("content"),
            key.field("algorithm")?.textValue == "m.megolm.v1.aes-sha2", let room = key.field("room_id")?.textValue,
            let sessionId = key.field("session_id")?.textValue, let text = key.field("session_key")?.textValue,
            let sessionKey = try? MegolmSessionKey(base64: text), let session = try? Megolm.inbound(from: sessionKey),
            session.sessionId.value == sessionId
        else {
            return
        }
        counts.roomKeysReceived &+= 1
        if let held = inbound[sessionId], held.session.firstKnownIndex <= session.firstKnownIndex {
            return
        }
        inbound[sessionId] = PeerInboundSession(session: session, senderKey: senderKey, room: room)
    }

    /// Decrypts an Olm ciphertext from the device whose identity key is `senderKey`: with a session it has, or, for a
    /// pre-key message, with a new inbound session on the one-time or fallback key it names (a one-time key is used up).
    private func decryptOlm(_ ciphertext: OlmCiphertext, from senderKey: String) -> SecretBytes? {
        let sessions = olmSessions[senderKey] ?? []
        for (position, session) in sessions.enumerated() {
            if case .preKey(let message) = ciphertext, Olm.matches(session, message) != .matches {
                continue
            }
            guard let decryption = try? Olm.decrypt(session, ciphertext) else {
                continue
            }
            olmSessions[senderKey]?[position] = decryption.successor
            return decryption.plaintext
        }
        guard case .preKey(let message) = ciphertext, let identity = try? Curve25519PublicKey(base64: senderKey) else {
            return nil
        }
        let oneTimeKey = oneTimeKeys[message.oneTimeKey] ?? fallbackKey.flatMap { $0.publicKey == message.oneTimeKey ? $0 : nil }
        guard let oneTimeKey,
            let creation = try? Olm.createInbound(account, peerIdentity: identity, message: message, oneTimeKey: oneTimeKey)
        else {
            return nil
        }
        oneTimeKeys[message.oneTimeKey] = nil
        olmSessions[senderKey, default: []].insert(creation.session, at: 0)
        counts.olmSessionsCreated &+= 1
        return creation.plaintext
    }

    /// Takes in a room's events: memberships and encryption from state, and each timeline event into the peer's view
    /// of the room, decrypted when it is encrypted.
    private func receiveRoom(_ room: String, events: [JSONValue], timeline: [JSONValue]) {
        var record = rooms[room] ?? PeerRoom(encrypted: false)
        for event in events {
            guard let type = event.field("type")?.textValue, let stateKey = event.field("state_key")?.textValue else {
                continue
            }
            if type == "m.room.member", let membership = event.field("content")?.field("membership")?.textValue {
                if membership == "join", record.memberships[stateKey] != "join" {
                    staleUsers.insert(stateKey)
                }
                record.memberships[stateKey] = membership
            }
            if type == "m.room.encryption" {
                record.encrypted = true
            }
        }
        rooms[room] = record
        if record.memberships[userId.rawValue] == "join" {
            pendingInvites.removeAll { $0 == room }
        }
        for event in timeline {
            guard let eventId = event.field("event_id")?.textValue, let sender = event.field("sender")?.textValue,
                let type = event.field("type")?.textValue
            else {
                continue
            }
            guard !(timelines[room] ?? []).contains(where: { $0.eventId == eventId }) else {
                continue
            }
            let content = event.field("content") ?? .members([])
            let outcome: PeerMessageOutcome
            if type == "m.room.encrypted" {
                outcome = decryptMegolm(content, room: room, eventId: eventId)
                if case .undecryptable(.missingSession) = outcome {
                    waiting.append(WaitingEvent(room: room, eventId: eventId, content: content))
                }
            } else {
                outcome = .plaintext(type: type, content: content)
            }
            timelines[room, default: []].append(PeerMessage(eventId: eventId, sender: sender, outcome: outcome))
        }
    }

    /// Decrypts a Megolm event's content, counting the outcome.
    private func decryptMegolm(_ content: JSONValue, room: String, eventId: String) -> PeerMessageOutcome {
        guard content.field("algorithm")?.textValue == "m.megolm.v1.aes-sha2",
            let sessionId = content.field("session_id")?.textValue, let text = content.field("ciphertext")?.textValue,
            let message = try? MegolmMessage(base64: text)
        else {
            counts.decryptionFailures &+= 1
            return .undecryptable(.malformed)
        }
        guard let held = inbound[sessionId], held.room == room,
            content.field("sender_key")?.textValue.map({ $0 == held.senderKey }) ?? true
        else {
            counts.decryptionFailures &+= 1
            return .undecryptable(.missingSession)
        }
        guard let decryption = try? Megolm.decryptNow(held.session, message, cache: ratchets),
            let plaintext = PeerSecrets.json(of: decryption.plaintext), plaintext.field("room_id")?.textValue == room,
            let type = plaintext.field("type")?.textValue
        else {
            counts.decryptionFailures &+= 1
            return .undecryptable(.failed)
        }
        let slot = MessageSlot(session: sessionId, index: decryption.index.value)
        if let seen = decryptedIndices[slot], seen != eventId {
            counts.replays &+= 1
            return .undecryptable(.replayed)
        }
        decryptedIndices[slot] = eventId
        counts.decrypted &+= 1
        return .decrypted(
            type: type, content: plaintext.field("content") ?? .members([]), session: sessionId, index: decryption.index.value)
    }

    /// Decrypts the waiting events whose session has arrived; the others keep waiting without another attempt.
    private func retryWaiting() {
        let pending = waiting
        waiting = []
        for event in pending {
            guard let session = event.content.field("session_id")?.textValue, inbound[session] != nil else {
                waiting.append(event)
                continue
            }
            let outcome = decryptMegolm(event.content, room: event.room, eventId: event.eventId)
            if case .undecryptable(.missingSession) = outcome {
                waiting.append(event)
                continue
            }
            guard let position = timelines[event.room]?.firstIndex(where: { $0.eventId == event.eventId }),
                let message = timelines[event.room]?[position]
            else {
                continue
            }
            timelines[event.room]?[position] = PeerMessage(eventId: message.eventId, sender: message.sender, outcome: outcome)
        }
        counts.waiting = waiting.count
    }

    // MARK: Wire

    /// Sends a request to `path` under the client API as this device and returns the JSON of a 2xx answer.
    private func call(_ method: HTTPMethod, _ path: String, query: [QueryItem] = [], body: JSONValue?)
        async throws(PeerError) -> JSONValue
    {
        let request = ServerRequest(
            method, "/_matrix/client/v3/" + path, query: query, body: body.map { .bytes($0.encoded()) } ?? .empty,
            caller: .bearer(accessToken))
        counts.requests &+= 1
        switch await connection.exchange(request) {
        case .failed(let fault):
            throw .transport(fault)
        case .refused:
            throw .cancelled
        case .answered(let answer):
            let json = try? JSONDocument.parse(answer.body).root.value()
            guard (200..<300).contains(answer.status) else {
                throw .refused(status: answer.status, errcode: json?.field("errcode")?.textValue)
            }
            guard let json else {
                throw .malformedAnswer("\(method.rawValue) \(path) answered no JSON")
            }
            return json
        }
    }

    /// The signed device keys.
    private func signedDeviceKeys() throws(PeerError) -> JSONValue {
        let device = deviceId.rawValue
        let unsigned: JSONValue = .members([
            ModelMember("algorithms", ["m.olm.v1.curve25519-aes-sha2", "m.megolm.v1.aes-sha2"]),
            ModelMember("device_id", .string(device)),
            ModelMember(
                "keys",
                .members([
                    ModelMember("curve25519:\(device)", .string(identityKey)),
                    ModelMember("ed25519:\(device)", .string(signingKey)),
                ])),
            ModelMember("user_id", .string(userId.rawValue)),
        ])
        return try signed(unsigned)
    }

    /// `count` new signed one-time keys, kept for inbound sessions.
    private func newOneTimeKeys(_ count: Int) throws(PeerError) -> JSONValue {
        var keys: [ModelMember] = []
        for _ in 0..<max(count, 0) {
            let key = try generateKey()
            keysMade &+= 1
            oneTimeKeys[key.publicKey] = key
            let unsigned: JSONValue = .members([ModelMember("key", .string(key.publicKey.base64))])
            keys.append(ModelMember("signed_curve25519:" + Self.keyId(keysMade), try signed(unsigned)))
        }
        return .members(keys)
    }

    /// `object` with this device's signature over its canonical JSON.
    private func signed(_ object: JSONValue) throws(PeerError) -> JSONValue {
        let signature: Ed25519Signature
        do {
            signature = try account.signingKey.sign(try CanonicalJSON.encode(object))
        } catch {
            throw .crypto("signing: \(error)")
        }
        return object.setting(
            "signatures",
            to: .members([
                ModelMember(
                    userId.rawValue, .members([ModelMember("ed25519:\(deviceId.rawValue)", .string(signature.base64))]))
            ]))
    }

    /// A new Curve25519 key.
    private func generateKey() throws(PeerError) -> Curve25519PrivateKey {
        do {
            return try Curve25519PrivateKey.generate()
        } catch {
            throw .crypto("curve25519: \(error)")
        }
    }

    /// The next transaction ID, also the ID of a verification flow the peer begins.
    func nextTransaction() -> String {
        transactions &+= 1
        return "peer-\(deviceId.rawValue)-\(transactions)"
    }

    /// The ID of the `number`-th key: zero-padded, so key-ID order is creation order.
    private static func keyId(_ number: Int) -> String {
        let digits = String(number)
        return "K" + String(repeating: "0", count: max(6 &- digits.count, 0)) + digits
    }

    /// `text` as one percent-encoded path segment.
    private static func segment(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? text
    }
}

/// Who a peer acts as on a server.
package struct PeerCredentials: Sendable {
    /// The user.
    package let userId: UserId
    /// The device.
    package let deviceId: DeviceId
    /// The device's access token.
    package let accessToken: AccessToken

    /// Credentials of `deviceId` of `userId` with `accessToken`.
    package init(userId: UserId, deviceId: DeviceId, accessToken: AccessToken) {
        self.userId = userId
        self.deviceId = deviceId
        self.accessToken = accessToken
    }
}

/// What an in-process peer did, counted exactly.
package struct PeerCounts: Sendable, Equatable {
    /// Requests sent.
    package var requests = 0
    /// Megolm events encrypted.
    package var messagesEncrypted = 0
    /// `m.room_key_bundle` notices sent, one per device.
    package var bundlesSent = 0
    /// Outbound Megolm sessions started.
    package var megolmSessionsCreated = 0
    /// `m.room_key` payloads sent, one per device per session.
    package var roomKeysSent = 0
    /// Sessions whose key a `.held` send kept back at their first message.
    package var roomKeysHeld = 0
    /// Olm sessions started, outbound and inbound.
    package var olmSessionsCreated = 0
    /// One-time keys claimed from other devices.
    package var oneTimeKeysClaimed = 0
    /// Devices or claimed keys refused for a bad signature.
    package var rejectedDevices = 0
    /// To-device events decrypted and addressed to this device.
    package var toDeviceDecrypted = 0
    /// To-device events that were not Olm messages for this device.
    package var toDeviceIgnored = 0
    /// Olm messages for this device that did not decrypt or were addressed to another.
    package var toDeviceFailures = 0
    /// Room keys received.
    package var roomKeysReceived = 0
    /// Megolm events decrypted.
    package var decrypted = 0
    /// Megolm decryption attempts that failed (a missing session counts at each attempt).
    package var decryptionFailures = 0
    /// Events whose (session, index) was already decrypted under another event ID.
    package var replays = 0
    /// Encrypted events still waiting for their session.
    package var waiting = 0
    /// `m.key.verification.*` messages sent.
    package var verificationSent = 0
    /// `m.key.verification.*` messages received and handled in a flow (or opening one).
    package var verificationReceived = 0
    /// `m.key.verification.*` messages received that named no flow of the peer's, came from a user the flow is not
    /// with, or came after the flow ended; the peer answers none of them (a to-device envelope names no device to
    /// answer).
    package var verificationIgnored = 0

    /// No counts.
    package init() {}
}

/// Why a peer call failed.
package enum PeerError: Error, Sendable, Equatable {
    /// The server answered with a non-2xx status.
    case refused(status: Int, errcode: String?)
    /// The connection failed.
    case transport(ServerFault)
    /// The server did not serve the request: the caller is gone.
    case cancelled
    /// A 2xx answer lacked what the operation needs.
    case malformedAnswer(String)
    /// A cryptographic operation failed.
    case crypto(String)
    /// The peer does not know the room.
    case unknownRoom
    /// The peer could not render a request: the reason.
    case unrenderable(String)
    /// A send asked to hold its room key in a room that is not encrypted.
    case notEncrypted
    /// `shareHeldRoomKeys(in:)` in a room where no send held its key.
    case noHeldRoomKey
    /// A verification step the flow cannot take.
    case verification(PeerVerificationRefusal)
}

/// One event of a room as a peer saw it.
package struct PeerMessage: Sendable, Equatable {
    /// The event ID.
    package let eventId: String
    /// The sender.
    package let sender: String
    /// What the peer made of it.
    package let outcome: PeerMessageOutcome

    /// The `body` of a decrypted or plaintext event's content.
    package var body: String? {
        switch outcome {
        case .decrypted(_, let content, _, _), .plaintext(_, let content): content.field("body")?.textValue
        case .undecryptable: nil
        }
    }
}

/// What a peer made of an event.
package enum PeerMessageOutcome: Sendable, Equatable {
    /// A Megolm event decrypted at `index` of `session`.
    case decrypted(type: String, content: JSONValue, session: String, index: UInt32)
    /// An event that was not encrypted.
    case plaintext(type: String, content: JSONValue)
    /// An encrypted event the peer could not decrypt.
    case undecryptable(UndecryptableReason)
}

/// Why a peer could not decrypt an event.
package enum UndecryptableReason: Sendable, Hashable {
    /// The content is not a Megolm event.
    case malformed
    /// The peer has no session for it (yet).
    case missingSession
    /// The session refused it: signature, index, MAC or plaintext.
    case failed
    /// Its (session, index) was decrypted before under another event ID.
    case replayed
}

/// Everything a forked peer starts from: the forked device's state but its counts, its `since` and its ratchet cache.
struct ForkedPeerState: Sendable {
    /// The user.
    let userId: UserId
    /// The device.
    let deviceId: DeviceId
    /// The device's token.
    let accessToken: AccessToken
    /// The Olm account.
    let account: OlmAccountSecrets
    /// Transactions sent so far.
    let transactions: Int
    /// One-time keys made so far.
    let keysMade: Int
    /// The one-time key target.
    let oneTimeKeyTarget: Int
    /// Unused one-time keys by public key.
    let oneTimeKeys: [Curve25519PublicKey: Curve25519PrivateKey]
    /// The fallback key.
    let fallbackKey: Curve25519PrivateKey?
    /// Rooms by ID.
    let rooms: [String: PeerRoom]
    /// Rooms invited to and not joined.
    let pendingInvites: [String]
    /// Known devices.
    let devices: [String: [String: PeerDevice]]
    /// Users whose device list is stale.
    let staleUsers: Set<String>
    /// Other users' master keys.
    let masterKeys: [String: String]
    /// The verification flows.
    let verificationFlows: [PeerSasFlow]
    /// The published master key.
    let masterKey: String?
    /// Olm sessions by the other device's Curve25519 key, newest first.
    let olmSessions: [String: [OlmSessionState]]
    /// Inbound Megolm sessions by session ID.
    let inbound: [String: PeerInboundSession]
    /// Event IDs of each decrypted slot.
    let decryptedIndices: [MessageSlot: String]
    /// Each room's events.
    let timelines: [String: [PeerMessage]]
    /// Encrypted events waiting for their session.
    let waiting: [WaitingEvent]
}

/// A room as a peer knows it.
struct PeerRoom: Sendable {
    /// Whether events are Megolm-encrypted.
    var encrypted: Bool
    /// Memberships by user ID.
    var memberships: [String: String] = [:]
    /// The outbound session.
    var outbound: PeerOutbound?
    /// The sessions whose key `.held` sends kept back, each at the index of its first held message, oldest first.
    var heldKeys: [MegolmOutboundState] = []
}

/// A peer's outbound Megolm session and who has its key.
struct PeerOutbound: Sendable {
    /// The session at its next index.
    var session: MegolmOutboundState
    /// Whether its key goes out as it sends or waits.
    var delivery: OutboundKeyDelivery
    /// Devices the key went to.
    var sharedWith: Set<DeviceReference> = []
}

/// How an outbound session's key reaches the room's devices.
enum OutboundKeyDelivery: Sendable, Equatable {
    /// Each send first shares it with the joined devices that lack it.
    case shared
    /// It waits for `shareHeldRoomKeys(in:)`; sends add messages to the session without sharing.
    case held
}

/// When the room key of an encrypted send reaches the room's other devices.
package enum PeerRoomKeyDelivery: Sendable, Equatable {
    /// Before the event is sent, over Olm to every joined device that lacks it (the spec's order): the event decrypts
    /// on arrival.
    case beforeSending
    /// Only when the test calls `shareHeldRoomKeys(in:)`: the event goes out in a session whose key no device has, so
    /// it arrives undecryptable and decrypts once the key comes (a key one clock step late). Consecutive held sends
    /// share one session; a send `.beforeSending` after them starts another, whose key it shares at once.
    case held
}

/// An inbound Megolm session of a peer.
struct PeerInboundSession: Sendable {
    /// The session.
    let session: MegolmInboundState
    /// The Curve25519 key of the device that sent the key.
    let senderKey: String
    /// The room it belongs to.
    let room: String
}

/// A user's device.
struct DeviceReference: Hashable, Sendable {
    /// The user ID.
    let user: String
    /// The device ID.
    let device: String
}

/// A Megolm message slot.
struct MessageSlot: Hashable, Sendable {
    /// The session ID.
    let session: String
    /// The message index.
    let index: UInt32
}

/// An encrypted event waiting for its session.
struct WaitingEvent: Sendable {
    /// The room.
    let room: String
    /// The event ID.
    let eventId: String
    /// The encrypted content.
    let content: JSONValue
}

/// Another device as a peer knows it, after checking its keys' self-signature.
struct PeerDevice: Sendable {
    /// The user ID.
    let userId: String
    /// The device ID.
    let deviceId: String
    /// The Curve25519 identity key.
    let identityKey: String
    /// The Ed25519 signing key.
    let signingKey: String

    /// The device's reference.
    var reference: DeviceReference {
        DeviceReference(user: userId, device: deviceId)
    }

    /// The device described by `keys`, when they name `user` and `device`, hold both keys and are signed by the
    /// Ed25519 key they hold.
    init?(checking keys: JSONValue, user: String, device: String) {
        guard keys.field("user_id")?.textValue == user, keys.field("device_id")?.textValue == device,
            let curve = keys.field("keys")?.field("curve25519:\(device)")?.textValue,
            let ed = keys.field("keys")?.field("ed25519:\(device)")?.textValue,
            Self.verify(keys, signedBy: ed, user: user, device: device)
        else {
            return nil
        }
        userId = user
        deviceId = device
        identityKey = curve
        signingKey = ed
    }

    /// The Curve25519 key of a claimed one-time key object, when this device signed it.
    func checkedOneTimeKey(_ object: JSONValue) -> Curve25519PublicKey? {
        guard let text = object.field("key")?.textValue, Self.verify(object, signedBy: signingKey, user: userId, device: deviceId)
        else {
            return nil
        }
        return try? Curve25519PublicKey(base64: text)
    }

    /// Whether `object` carries a valid signature of `user`'s `device` with `key` over its canonical JSON without
    /// `signatures` and `unsigned`.
    static func verify(_ object: JSONValue, signedBy key: String, user: String, device: String) -> Bool {
        guard let text = object.field("signatures")?.field(user)?.field("ed25519:\(device)")?.textValue,
            let signature = try? Ed25519Signature(base64: text), let publicKey = try? Ed25519PublicKey(base64: key),
            let canonical = try? CanonicalJSON.encode(object.removing(["signatures", "unsigned"]))
        else {
            return false
        }
        return publicKey.verifies(signature, over: canonical) == .valid
    }
}
