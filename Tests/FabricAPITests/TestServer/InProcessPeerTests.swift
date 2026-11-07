import FabricAPI
import FabricCore
import FabricJSON
import FabricTestServer
import FabricTestTime
import Foundation
import Testing

/// `InProcessPeer` on a `ServerModel`: room keys shared over Olm to every joined device with checked keys, Megolm
/// decryption with exact counts, late keys, replays and devices whose keys are not self-signed (docs/TESTING.md 2,
/// "Servers").
struct InProcessPeerTests {
    /// Alice sends a hundred messages and rotates her session before the 26th, 51st and 76th, and Bob syncs after every
    /// tenth, so each window holds all ten new events as tuwunel's ten-event window gives them: Bob decrypts every
    /// one, four sessions of 25 messages at indices 0 to 24, from four room keys that arrived over one Olm session on
    /// one claimed one-time key, with no failure, replay or waiting event.
    @Test func peerDecryptsAHundredMessagesAcrossThreeRotationsWithExactCounts() async throws {
        // Arrange
        let world = try await PeerWorld.make()
        let room = world.room
        let alice = world.alice
        let bob = world.bob

        // Act
        for number in 1...100 {
            if [26, 51, 76].contains(number) {
                await alice.rotate(room)
            }
            try await alice.send(text: "message \(number)", in: room)
            if number.isMultiple(of: 10) {
                try await bob.sync()
            }
        }

        // Assert
        let decrypted = await bob.messages(in: room).compactMap(DecryptedMessage.init)
        #expect(decrypted.map(\.body) == (1...100).map { "message \($0)" })
        let sessions = decrypted.map(\.session).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        #expect(sessions.count == 4)
        #expect(sessions.map { session in decrypted.filter { $0.session == session }.map(\.index) } == Array(
            repeating: (0..<25).map { UInt32($0) }, count: 4))
        let received = await bob.counts
        #expect(received.decrypted == 100)
        #expect(received.decryptionFailures == 0)
        #expect(received.replays == 0)
        #expect(received.waiting == 0)
        #expect(received.roomKeysReceived == 4)
        #expect(received.toDeviceDecrypted == 4)
        #expect(received.olmSessionsCreated == 1)
        let sent = await alice.counts
        #expect(sent.messagesEncrypted == 100)
        #expect(sent.megolmSessionsCreated == 4)
        #expect(sent.roomKeysSent == 4)
        #expect(sent.olmSessionsCreated == 1)
        #expect(sent.oneTimeKeysClaimed == 1)
        #expect(world.server.count(matching: Self.claims) == 1)
        #expect(world.server.count(matching: Self.toDevice) == 4)
    }

    /// Two forks of Bob made after Alice's message and before Bob syncs start from his keys and sessions with their
    /// counts at zero: each opens the inbound Olm session on the one-time key Alice claimed (the same private key, which
    /// the other fork's use did not consume), takes the room key and decrypts the message once; the first then tops the
    /// server's one-time keys up again, so the second makes its sync alone. Bob himself is left as he was.
    @Test func forksOfAPeerDecryptFromItsStateIndependentlyWithCountsOfTheirOwn() async throws {
        // Arrange
        let world = try await PeerWorld.make()
        try await world.alice.send(text: "forked", in: world.room)
        let before = await world.bob.counts
        let first = await world.bob.fork(over: world.server)
        let second = await world.bob.fork(over: world.server)

        // Act
        let firstCounts = try await first.sync()
        let secondCounts = try await second.sync()

        // Assert
        var expected = PeerCounts()
        expected.requests = 2
        expected.olmSessionsCreated = 1
        expected.toDeviceDecrypted = 1
        expected.roomKeysReceived = 1
        expected.decrypted = 1
        #expect(firstCounts == expected)
        expected.requests = 1
        #expect(secondCounts == expected)
        #expect(await first.messages(in: world.room).compactMap(\.body) == ["forked"])
        #expect(await second.messages(in: world.room).compactMap(\.body) == ["forked"])
        #expect(await world.bob.counts == before)
        #expect(await world.bob.messages(in: world.room).compactMap(\.body) == [])
    }

    /// A room key that reaches Bob after the event it opens leaves the event waiting, counted as one failure; when the
    /// key arrives, the next sync decrypts the event and nothing waits.
    @Test func eventWhoseRoomKeyArrivesLaterIsDecryptedWhenTheKeyComes() async throws {
        // Arrange
        let world = try await PeerWorld.make()
        world.server.enqueue(.response(.ok([:])), for: Self.toDevice)
        try await world.alice.send(text: "early", in: world.room)
        try await world.bob.sync()
        let waitingBefore = await world.bob.counts.waiting
        let dropped = try Self.toDeviceContent(in: world.server.exchanges(matching: Self.toDevice)[0].request, for: world.bobAccount)

        // Act
        world.model.deliverToDevice(type: "m.room.encrypted", content: dropped, from: world.alice.userId, to: world.bobAccount)
        try await world.bob.sync()

        // Assert
        #expect(waitingBefore == 1)
        let counts = await world.bob.counts
        #expect(counts.waiting == 0)
        #expect(counts.decrypted == 1)
        #expect(counts.decryptionFailures == 1)
        #expect(await world.bob.messages(in: world.room).compactMap(DecryptedMessage.init).map(\.body) == ["early"])
    }

    /// Alice's thread reply in the encrypted room leaves her device with its `m.relates_to` in the cleartext of the
    /// `m.room.encrypted` event and not in the encrypted payload, as the spec has clients send relations, and Bob still
    /// decrypts its body.
    @Test func anEncryptedThreadReplyCarriesItsRelationInTheCleartext() async throws {
        // Arrange
        let world = try await PeerWorld.make()
        let root = try await world.alice.send(text: "root", in: world.room)
        let relation: JSONValue = ["rel_type": "m.thread", "event_id": .string(root.rawValue)]
        let send = RequestPattern(.put, pathPrefix: "/_matrix/client/v3/rooms/\(world.room.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")/send/")

        // Act
        try await world.alice.send(["msgtype": "m.text", "body": "reply", "m.relates_to": relation], type: "m.room.message", in: world.room)
        try await world.bob.sync()
        let wire = try #require(world.server.exchanges(matching: send).last?.request.body.json)

        // Assert
        guard case .parsed(let document) = wire else {
            Issue.record("the reply's body is not JSON")
            return
        }
        #expect(document.root["m.relates_to"]?["rel_type"].flatMap { try? $0.decode(String.self) } == "m.thread")
        #expect(document.root["m.relates_to"]?["event_id"].flatMap { try? $0.decode(String.self) } == root.rawValue)
        #expect(document.root["ciphertext"] != nil)
        #expect(await world.bob.messages(in: world.room).compactMap(DecryptedMessage.init).map(\.body) == ["root", "reply"])
    }

    /// After her first message, Alice shares the room's history with Bob: one upload of the encrypted bundle, then one
    /// `sendToDevice` of `m.room.encrypted` holding one Olm message for Bob's device from Alice's identity key, which
    /// Bob's next `/sync` delivers and his device decrypts; the share counts one notice.
    @Test func aHistoryShareUploadsTheBundleAndSendsItsNoticeOverOlmToEachDeviceOfTheInvitee() async throws {
        // Arrange
        let world = try await PeerWorld.make()
        let upload = RequestPattern(.post, "/_matrix/media/v3/upload")
        world.server.answerAlways(upload, with: .response(.ok(["content_uri": "mxc://example.org/bundle"])))
        try await world.alice.send(text: "history", in: world.room)
        try await world.bob.sync()
        let decryptedBefore = await world.bob.counts.toDeviceDecrypted
        let notices = RequestPattern(.put, pathPrefix: "/_matrix/client/v3/sendToDevice/m.room.encrypted/")
        let noticesBefore = world.server.count(matching: notices)

        // Act
        let uri = try await world.alice.shareHistory(of: world.room, with: world.bob.userId)
        try await world.bob.sync()
        let decryptedAfter = await world.bob.counts.toDeviceDecrypted
        let sent = world.server.exchanges(matching: notices).dropFirst(noticesBefore).compactMap { exchange -> JSONValue? in
            guard case .parsed(let document) = exchange.request.body.json else {
                return nil
            }
            return try? document.root.value()
        }

        // Assert
        let bob = world.bobAccount.userId.rawValue
        let message = sent.first?.field("messages")?.field(bob)?.field(world.bobAccount.deviceId.rawValue)
        #expect(uri == "mxc://example.org/bundle")
        #expect(world.server.count(matching: upload) == 1)
        #expect(sent.count == 1)
        #expect(sent.first?.field("messages")?.objectMembers?.map(\.key.rawValue) == [bob])
        #expect(message?.field("algorithm")?.textValue == "m.olm.v1.curve25519-aes-sha2")
        #expect(decryptedAfter == decryptedBefore + 1)
        #expect(await world.alice.counts.bundlesSent == 1)
    }

    /// The same Megolm message sent again under a new event ID decrypts once and is counted as a replay the second
    /// time.
    @Test func megolmMessageSentAgainUnderAnotherEventIsCountedAsAReplay() async throws {
        // Arrange
        let world = try await PeerWorld.make()
        try await world.alice.send(text: "once", in: world.room)
        let encrypted = try #require(world.model.timeline(of: world.room).last { $0.type == "m.room.encrypted" })
        let resend = ServerRequest(
            .put, "/_matrix/client/v3/rooms/\(Self.encoded(world.room.rawValue))/send/m.room.encrypted/replay",
            body: .bytes(encrypted.content.encoded()), caller: .bearer(world.aliceAccount.accessToken))

        // Act
        _ = await world.server.exchange(resend)
        try await world.bob.sync()

        // Assert
        let counts = await world.bob.counts
        #expect(counts.decrypted == 1)
        #expect(counts.replays == 1)
        let outcomes = await world.bob.messages(in: world.room).suffix(2).map(\.outcome)
        #expect(outcomes.last == .undecryptable(.replayed))
    }

    /// A member whose uploaded device keys are not signed by the Ed25519 key they hold is refused when Alice queries
    /// it: her room key goes to Bob alone and she claims no key of the member.
    @Test func memberWhoseDeviceKeysAreNotSelfSignedNeverGetsTheRoomKey() async throws {
        // Arrange
        let world = try await PeerWorld.make()
        let mallory = try world.model.registerUser("mallory")
        try await world.alice.invite(mallory.userId, to: world.room)
        let device = mallory.deviceId.rawValue
        let forged: JSONValue = [
            "user_id": .string(mallory.userId.rawValue), "device_id": .string(device),
            "algorithms": ["m.olm.v1.curve25519-aes-sha2", "m.megolm.v1.aes-sha2"],
            "keys": .object(
                JSONObject(members: [
                    JSONObject.Member(key: JSONKey("curve25519:\(device)"), value: .string(world.bob.identityKey)),
                    JSONObject.Member(key: JSONKey("ed25519:\(device)"), value: .string(world.alice.signingKey)),
                ])),
            "signatures": .object(
                JSONObject(members: [
                    JSONObject.Member(
                        key: JSONKey(mallory.userId.rawValue),
                        value: .object(
                            JSONObject(members: [
                                JSONObject.Member(
                                    key: JSONKey("ed25519:\(device)"), value: .string(String(repeating: "A", count: 86)))
                            ])))
                ])),
        ]
        _ = await world.server.exchange(
            ServerRequest(
                .post, "/_matrix/client/v3/keys/upload", body: .bytes((["device_keys": forged] as JSONValue).encoded()),
                caller: .bearer(mallory.accessToken)))
        _ = await world.server.exchange(
            ServerRequest(
                .post, "/_matrix/client/v3/rooms/\(Self.encoded(world.room.rawValue))/join", body: .bytes([123, 125]),
                caller: .bearer(mallory.accessToken)))
        try await world.alice.sync()

        // Act
        try await world.alice.send(text: "not for mallory", in: world.room)

        // Assert
        let counts = await world.alice.counts
        #expect(counts.rejectedDevices == 1)
        #expect(counts.roomKeysSent == 1)
        #expect(counts.oneTimeKeysClaimed == 1)
        #expect(world.model.queuedToDevice(for: mallory) == 0)
    }

    /// `PUT /sendToDevice/...`.
    static let toDevice = RequestPattern(.put, pathPrefix: "/_matrix/client/v3/sendToDevice/")
    /// `POST /keys/claim`.
    static let claims = RequestPattern(.post, "/_matrix/client/v3/keys/claim")

    /// The content `request`, a `PUT /sendToDevice`, carried for `account`'s device.
    static func toDeviceContent(in request: ServerRequest, for account: ModelAccount) throws -> JSONValue {
        guard case .parsed(let document) = request.body.json else {
            throw PeerTestFailure.noBody
        }
        let messages = try document.root.member("messages").member(JSONKey(account.userId.rawValue))
        return try messages.member(JSONKey(account.deviceId.rawValue)).value()
    }

    /// `text` percent-encoded as one path segment.
    static func encoded(_ text: String) -> String {
        text.replacingOccurrences(of: "!", with: "%21").replacingOccurrences(of: ":", with: "%3A")
    }
}

/// Two peers on one server model: Alice made an encrypted room, Bob joined it, both uploaded keys and synced, so the
/// next send of Alice shares her session with Bob.
struct PeerWorld {
    /// The server.
    let server: MemoryHomeserver
    /// Its model.
    let model: ServerModel
    /// Alice's account.
    let aliceAccount: ModelAccount
    /// Bob's account.
    let bobAccount: ModelAccount
    /// Alice.
    let alice: InProcessPeer
    /// Bob.
    let bob: InProcessPeer
    /// The room.
    let room: RoomId

    /// The world, set up through the model's routes.
    static func make() async throws -> PeerWorld {
        let server = MemoryHomeserver(time: ManualTimeSource())
        let model = ServerModel(server: server)
        let aliceAccount = try model.registerUser("alice")
        let bobAccount = try model.registerUser("bob")
        let alice = try InProcessPeer(connection: server, account: aliceAccount)
        let bob = try InProcessPeer(connection: server, account: bobAccount)
        try await alice.uploadKeys(oneTimeKeys: 5)
        try await bob.uploadKeys(oneTimeKeys: 5)
        let room = try await alice.createRoom(inviting: [bob.userId])
        try await bob.sync()
        try await bob.join(room)
        try await bob.sync()
        try await alice.sync()
        return PeerWorld(
            server: server, model: model, aliceAccount: aliceAccount, bobAccount: bobAccount, alice: alice, bob: bob,
            room: room)
    }
}

/// A decrypted message of a peer's view of a room.
struct DecryptedMessage: Equatable {
    /// The content's body.
    let body: String?
    /// The Megolm session.
    let session: String
    /// The message index.
    let index: UInt32

    /// The decrypted message of `message`, or `nil` for any other outcome.
    init?(_ message: PeerMessage) {
        guard case .decrypted(_, let content, let session, let index) = message.outcome else {
            return nil
        }
        body = content.field("body")?.textValue
        self.session = session
        self.index = index
    }
}

/// Why a peer test could not read what it needs.
enum PeerTestFailure: Error {
    /// A request had no JSON body.
    case noBody
}
