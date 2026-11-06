import FabricAPI
import FabricCore
import FabricE2EE
import FabricJSON
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Testing

/// What a guest's owner sends while another person talks to it (EI 1.36, PN 1.3.7, DC 9.10): the replacement of the
/// system suite's guest request set, in process. A guest owned by the production runtime of the app or the agent
/// (`GuestWorld`) shares a plain and an encrypted room with Bob, an `InProcessPeer`; Bob sends a message to each, a
/// mention, an encrypted event no session opens and a key request addressed to the guest's device; the guest marks one
/// room read and the other unread and answers Bob; Bob then removes the guest from a third room. Every request of the guest's device is on the spec's list for v1.19 or needs no token
/// (`GuestRequestJudge`); a guest answers no key request and asks for no key (no `m.room_key_request`,
/// `m.forwarded_room_key` or `m.room_key.withheld` to-device send), publishes no read marker (a guest holds its markers,
/// DC 9.10), reads no `/joined_rooms` or `/keys/changes`; its answer reaches the room, it still decrypts Bob's message
/// and it stores the removal as a leave. Every read follows a settle; no clock moves.
@Suite(.scratchDirectory)
struct GuestSessionRequestsTests {
    /// The session in the app and in the agent.
    @Test(arguments: [RuntimeRole.app, .agent])
    func aGuestOwnersSessionSendsOnlyGuestListedOperations(_ role: RuntimeRole) async throws {
        // Arrange
        let world = try await GuestWorld.make(role: role, versions: ["v1.1", "v1.2", "v1.19"])
        let launch = try await world.launch()
        let bobAccount = try world.model.registerUser("bob")
        let bob = try InProcessPeer(connection: world.server, account: bobAccount)
        try await bob.uploadKeys()
        let plain = try await bob.createRoom(inviting: [world.guest.userId], encrypted: false)
        let encrypted = try await bob.createRoom(inviting: [world.guest.userId], encrypted: true)
        let removed = try await bob.createRoom(inviting: [world.guest.userId], encrypted: false)
        await world.time.settle()
        for room in [plain, encrypted, removed] {
            try await launch.join(room)
        }
        _ = try await bob.sync()
        let start = world.server.exchanges.count

        // Act
        _ = try await bob.send(text: "plain message", in: plain)
        let secret = try await bob.send(text: "secret message", in: encrypted)
        _ = try await bob.send(["msgtype": "m.text", "body": "hi guest", "m.mentions": ["user_ids": [.string(world.guest.userId.rawValue)]]], type: "m.room.message", in: plain)
        await world.act(
            as: bobAccount, .put, "/_matrix/client/v3/rooms/\(GuestWorld.segment(encrypted))/send/m.room.encrypted/undecryptable",
            body: [
                "algorithm": "m.megolm.v1.aes-sha2", "ciphertext": "AwgAEhAgnotarealsession", "sender_key": "c2VuZGVya2V5c2VuZGVya2V5c2VuZGVya2V5c2Vu",
                "session_id": "bm90YXNlc3Npb25ub3Rhc2Vzc2lvbm5vdGFzZXNz", "device_id": .string(bobAccount.deviceId.rawValue),
            ])
        world.model.deliverToDevice(
            type: "m.room_key_request",
            content: [
                "action": "request", "request_id": "keyrequest-1", "requesting_device_id": .string(bobAccount.deviceId.rawValue),
                "body": [
                    "algorithm": "m.megolm.v1.aes-sha2", "room_id": .string(encrypted.rawValue),
                    "sender_key": "c2VuZGVya2V5c2VuZGVya2V5c2VuZGVya2V5c2Vu", "session_id": "bm90YXNlc3Npb25ub3Rhc2Vzc2lvbm5vdGFzZXNz",
                ],
            ], from: bobAccount.userId, to: world.guest)
        await world.time.settle()
        try await launch.submit(
            MarkRoomReadCommand(room: plain, receipt: .read, evidence: ReadEvidence(userAction: .markRoomRead)), lane: .independent)
        try await launch.submit(SetMarkedUnreadCommand(room: encrypted, flag: .yes), lane: .independent)
        let reply = SendRoomEventCommand(
            room: plain, transaction: .generate(), eventType: try EventType("m.room.message"), content: ["msgtype": "m.text", "body": "hello Bob"])
        try await launch.submit(reply, lane: reply.queue)
        await world.act(
            as: bobAccount, .post, "/_matrix/client/v3/rooms/\(GuestWorld.segment(removed))/kick",
            body: ["user_id": .string(world.guest.userId.rawValue), "reason": "bye"])
        let requests = world.guestRequests(from: start)
        let decrypted = try await Self.body(of: secret, in: launch)
        let removedMembership = try await launch.owner().readers.read { snapshot throws(StoreFailure) in
            try snapshot.query(SessionMembershipQuery.own, removed.rawValue).first
        }.value
        await launch.quit()
        world.server.shutDown()
        let unlisted = try GuestRequestJudge.unlisted(requests, advertising: SpecVersion(major: 1, minor: 19))
        let keySharing = requests.filter { request in
            ["/sendToDevice/m.room_key_request/", "/sendToDevice/m.forwarded_room_key/", "/sendToDevice/m.room_key.withheld/"].contains { request.path.contains($0) }
        }
        let unlistedReads = requests.filter { $0.path.hasSuffix("/joined_rooms") || $0.path.hasSuffix("/keys/changes") }
        let markers = requests.filter { $0.path.contains("/receipt/") || $0.path.hasSuffix("/read_markers") || $0.path.contains("/account_data/") }
        let answers = requests.filter { $0.method == .put && $0.path.contains("/rooms/\(GuestWorld.segment(plain))/send/m.room.message/") }

        // Assert
        #expect(unlisted == [])
        #expect(keySharing.map(\.path) == [])
        #expect(unlistedReads.map(\.path) == [])
        #expect(markers.map(\.path) == [])
        #expect(answers.count == 1)
        #expect(requests.contains { $0.path == "/_matrix/client/v3/sync" })
        #expect(decrypted == "secret message")
        #expect(removedMembership == OwnMembership.left.rawValue)
    }

    /// The decrypted `body` of `event` in the guest's store.
    static func body(of event: EventId, in launch: GuestLaunch) async throws -> String? {
        try await launch.owner().readers.read { snapshot throws(StoreFailure) in
            let reader = DecryptedPayloadReader()
            guard case .interned(let reference) = try snapshot.lookup(event), case .decrypted(let decrypted) = try reader.read(reference.nid, in: snapshot),
                let contents = try? decrypted.payload.contents()
            else {
                return nil
            }
            return try? contents.content.document().root.decode(String.self, at: "body")
        }.value
    }
}

/// A room's own membership in the guest's store.
private enum SessionMembershipQuery: StoreQuery {
    /// `room_meta.own_membership`, by room ID.
    case own

    /// The room ID.
    typealias Bindings = String
    /// The code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT m.own_membership FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
