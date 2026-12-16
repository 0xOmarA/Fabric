import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestServer
import Foundation
import Testing

/// The server facts the send pipeline's lost-response rules rest on, each checked once against tuwunel in plain HTTP on a
/// tenant of the shared server (docs/TESTING.md 2, "Servers"; backbone 4.5, BB-A19): FabricSyncTests'
/// `LostResponseVerificationTests` script these answers on a scripted server, so a tuwunel that answers otherwise fails
/// here and nowhere else. Every check is a request and its answer; nothing waits.
struct ServerFactsInteropTests {
    /// After losing a response the outbox repeats the original transaction. Another device may use the same ID.
    @Test func sendIsIdempotentPerDevice() async throws {
        let tenant = try await ServerFarm.shared.tenant()
        let alice = try await tenant.registerUser(prefix: "alice")
        let login = try await tenant.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(alice.userID.rawValue)],
                    "password": .string(alice.password),
                ]), as: nil
        ).document().root
        let second = try TestAccount(
            userID: alice.userID, deviceID: DeviceId(login.decode(String.self, at: "device_id")),
            accessToken: login.decode(String.self, at: "access_token"), password: alice.password)
        let room = try await Self.call(tenant, .post, "createRoom", body: [:], as: alice).document().root.decode(String.self, at: "room_id")
        func send(_ device: TestAccount, _ body: String) async throws -> String {
            try await Self.call(
                tenant, .put, "rooms/\(Self.segment(room))/send/m.room.message/t1",
                body: ["msgtype": "m.text", "body": .string(body)], as: device
            ).document().root.decode(String.self, at: "event_id")
        }
        let original = try await send(alice, "one")
        let retry = try await send(alice, "two")
        let independent = try await send(second, "three")
        #expect(retry == original)
        #expect(independent != original)

        let sync = try await Self.call(tenant, .get, "sync", as: second).document().root.value()
        let events = try #require(sync.field("rooms")?.field("join")?.field(room)?.field("timeline")?.field("events")?.arrayElements)
        let messages = events.filter { $0.field("type") == "m.room.message" }
        #expect(messages.compactMap { $0.field("event_id")?.textValue } == [original, independent])
        #expect(messages.compactMap { $0.field("content")?.field("body")?.textValue } == ["one", "three"])
        #expect(messages.map { $0.field("unsigned")?.field("transaction_id")?.textValue } == ["t1", "t1"])
    }

    /// A kick repeated after the first one removed the user (what a retry after a lost response sends) is refused with
    /// `403 M_FORBIDDEN`, the code of a real refusal too, and the member event then states `leave`: so the code alone
    /// cannot tell "already done" from "not allowed", and `sync.membership` reads the member event back.
    @Test func repeatedKickOfAUserWhoLeftIsRefusedForbiddenAndReadsBackLeave() async throws {
        let tenant = try await ServerFarm.shared.tenant()
        let alice = try await tenant.registerUser(prefix: "alice")
        let bob = try await tenant.registerUser(prefix: "bob")
        let room = try await Self.call(
            tenant, .post, "createRoom", body: ["preset": "private_chat", "invite": [.string(bob.userID.rawValue)]], as: alice
        ).document().root.decode(String.self, at: "room_id")
        let encoded = Self.segment(room)
        _ = try await Self.call(tenant, .post, "rooms/\(encoded)/join", body: [:], as: bob).requiring(status: 200..<300, path: "join")
        let kick: JSONValue = ["user_id": .string(bob.userID.rawValue)]

        let first = try await Self.call(tenant, .post, "rooms/\(encoded)/kick", body: kick, as: alice)
        let repeated = try await Self.call(tenant, .post, "rooms/\(encoded)/kick", body: kick, as: alice)
        let member = try await Self.call(tenant, .get, "rooms/\(encoded)/state/m.room.member/\(Self.segment(bob.userID.rawValue))", as: alice)
        let joined = try await Self.call(tenant, .get, "rooms/\(encoded)/joined_members", as: alice)

        #expect(first.status == 200)
        #expect(repeated.status == 403)
        #expect(try repeated.document().root.decode(String.self, at: "errcode") == "M_FORBIDDEN")
        #expect(member.status == 200)
        #expect(try member.document().root.decode(String.self, at: "membership") == "leave")
        #expect(try JSONObject(json: try joined.document().root.member("joined")).keys == [JSONKey(alice.userID.rawValue)])
    }

    /// `creation_content`'s `app.fabric.idempotency_key` is kept in the room's `m.room.create`, and the room is listed
    /// in `/joined_rooms` at once: the two reads that find a creation whose response was lost (BB-A19).
    @Test func creationContentKeyIsKeptInTheCreateEventOfAJoinedRoom() async throws {
        let tenant = try await ServerFarm.shared.tenant()
        let alice = try await tenant.registerUser(prefix: "alice")
        let key = tenant.name("creation-key")

        let created = try await Self.call(
            tenant, .post, "createRoom", body: ["name": "Created once", "creation_content": ["app.fabric.idempotency_key": .string(key)]], as: alice)
        let room = try created.document().root.decode(String.self, at: "room_id")
        let joined = try await Self.call(tenant, .get, "joined_rooms", as: alice)
        let create = try await Self.call(tenant, .get, "rooms/\(Self.segment(room))/state/m.room.create/", as: alice)

        #expect(created.status == 200)
        #expect(try joined.document().root.decode([String].self, at: "joined_rooms") == [room])
        #expect(create.status == 200)
        #expect(try create.document().root.decode(String.self, at: "app.fabric.idempotency_key") == key)
    }

    /// One client-server request as `account`; the answer whatever its status.
    static func call(
        _ tenant: TestTenant, _ method: HTTPMethod, _ path: String, body: JSONValue? = nil, as account: TestAccount
    ) async throws -> RawJSONResponse {
        try await tenant.request(RawAdminRequest(method: method, path: "/_matrix/client/v3/" + path, body: body), as: account)
    }

    /// One percent-encoded path segment (only unreserved characters stay literal, so `!`, `@` and `:` are encoded).
    static func segment(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? text
    }
}
