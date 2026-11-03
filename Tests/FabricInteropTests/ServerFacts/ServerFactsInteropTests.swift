import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation
import Testing

/// The server facts the send pipeline's lost-response rules rest on, each checked once against tuwunel in plain HTTP on a
/// tenant of the shared server (docs/TESTING.md 2, "Servers"; backbone 4.5, BB-A19): FabricSyncTests'
/// `LostResponseVerificationTests` script these answers on a scripted server, so a tuwunel that answers otherwise fails
/// here and nowhere else. Every check is a request and its answer; nothing waits.
struct ServerFactsInteropTests {
    /// A kick repeated after the first one removed the user (what a retry after a lost response sends) is refused with
    /// `403 M_FORBIDDEN`, the code of a real refusal too, and the member event then states `leave`: so the code alone
    /// cannot tell "already done" from "not allowed", and `sync.membership` reads the member event back.
    @Test func repeatedKickOfAUserWhoLeftIsRefusedForbiddenAndReadsBackLeave() async throws {
        // Arrange
        let tenant = try await ServerFarm.shared.tenant()
        let alice = try await tenant.registerUser(prefix: "alice")
        let bob = try await tenant.registerUser(prefix: "bob")
        let room = try await Self.call(
            tenant, .post, "createRoom", body: ["preset": "private_chat", "invite": [.string(bob.userID.rawValue)]], as: alice
        ).document().root.decode(String.self, at: "room_id")
        let encoded = Self.segment(room)
        _ = try await Self.call(tenant, .post, "rooms/\(encoded)/join", body: [:], as: bob).requiring(status: 200..<300, path: "join")
        let kick: JSONValue = ["user_id": .string(bob.userID.rawValue)]

        // Act
        let first = try await Self.call(tenant, .post, "rooms/\(encoded)/kick", body: kick, as: alice)
        let repeated = try await Self.call(tenant, .post, "rooms/\(encoded)/kick", body: kick, as: alice)
        let member = try await Self.call(tenant, .get, "rooms/\(encoded)/state/m.room.member/\(Self.segment(bob.userID.rawValue))", as: alice)
        let joined = try await Self.call(tenant, .get, "rooms/\(encoded)/joined_members", as: alice)

        // Assert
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
        // Arrange
        let tenant = try await ServerFarm.shared.tenant()
        let alice = try await tenant.registerUser(prefix: "alice")
        let key = tenant.name("creation-key")

        // Act
        let created = try await Self.call(
            tenant, .post, "createRoom", body: ["name": "Created once", "creation_content": ["app.fabric.idempotency_key": .string(key)]], as: alice)
        let room = try created.document().root.decode(String.self, at: "room_id")
        let joined = try await Self.call(tenant, .get, "joined_rooms", as: alice)
        let create = try await Self.call(tenant, .get, "rooms/\(Self.segment(room))/state/m.room.create/", as: alice)

        // Assert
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
