import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation
import Testing

/// The fault proxy's `guest_strict` rule against tuwunel (ES 1.13.3, EI 1.36): the proxy's own oracle, read from the
/// module's links and `added-in` markers in the spec copy, never from Fabric's table.
@Suite(.serialized, .reservedServerSlots(1), .timeLimit(.minutes(5)))
struct GuestStrictHarnessTests {
    /// On a guest token the rule refuses what the module forbids (an `avatar_url` write, an `m.tz` write, a `GET /events`
    /// without `room_id`) with 403 `M_GUEST_ACCESS_FORBIDDEN`, each counted, and forwards a display-name set and delete
    /// and a peek with `room_id`; with `/versions` rewritten to advertise up to v1.15 the display-name delete (added in
    /// v1.16) is refused too. Member tokens and requests without a token are never refused. A rule read from the links
    /// alone (no prose restriction) would forward the `avatar_url` and `m.tz` writes, and one that ignores the markers
    /// would forward the delete on v1.15.
    @Test func guestStrictRefusesWhatTheModuleForbids() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "guests", guests: .allowed)) { instance in
            try await withProxy(for: instance) { proxy in
                // Arrange
                let entries = try await proxy.enableGuestStrict()
                let http = HarnessHTTP(baseURL: proxy.url)
                _ = try await http.send(RawAdminRequest(method: .get, path: "/_matrix/client/versions"))
                let guest = try await http.send(
                    RawAdminRequest(method: .post, path: "/_matrix/client/v3/register", query: ["kind": "guest"], body: ["initial_device_display_name": "probe"])
                ).requiring(status: 200..<300, path: "register guest").document().root
                let token = try guest.decode(String.self, at: "access_token")
                let user = try guest.decode(String.self, at: "user_id")
                let member = try await instance.registerUser(prefix: "member")
                let room = try await http.send(
                    RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: ["preset": "public_chat"]), bearer: member.accessToken
                ).requiring(status: 200..<300, path: "createRoom").document().root.decode(String.self, at: "room_id")
                let profile = "/_matrix/client/v3/profile/\(Self.encoded(user))"

                // Act
                let avatar = try await http.send(RawAdminRequest(method: .put, path: profile + "/avatar_url", body: ["avatar_url": "mxc://x/y"]), bearer: token)
                let timeZone = try await http.send(RawAdminRequest(method: .put, path: profile + "/m.tz", body: ["m.tz": "Europe/Berlin"]), bearer: token)
                let events = try await http.send(RawAdminRequest(method: .get, path: "/_matrix/client/v3/events", query: ["timeout": "0"]), bearer: token)
                let name = try await http.send(RawAdminRequest(method: .put, path: profile + "/displayname", body: ["displayname": "Ada"]), bearer: token)
                let deletion = try await http.send(RawAdminRequest(method: .delete, path: profile + "/displayname"), bearer: token)
                let peek = try await http.send(
                    RawAdminRequest(method: .get, path: "/_matrix/client/v3/events", query: ["timeout": "0", "room_id": room]), bearer: token)
                let memberAvatar = try await http.send(
                    RawAdminRequest(method: .put, path: "/_matrix/client/v3/profile/\(Self.encoded(member.userID.rawValue))/avatar_url", body: ["avatar_url": "mxc://x/y"]),
                    bearer: member.accessToken)
                let before = try await proxy.counters().guestForbidden
                try await proxy.addRule(
                    ProxyMatch(path: "^/_matrix/client/versions$"), .rewrite([.set(path: "versions", value: ["v1.1", "v1.2", "v1.15"])]))
                _ = try await http.send(RawAdminRequest(method: .get, path: "/_matrix/client/versions"))
                let deletionOn115 = try await http.send(RawAdminRequest(method: .delete, path: profile + "/displayname"), bearer: token)
                let after = try await proxy.counters().guestForbidden

                // Assert
                #expect(entries == 26)
                #expect(try Self.isGuestRefusal(avatar))
                #expect(try Self.isGuestRefusal(timeZone))
                #expect(try Self.isGuestRefusal(events))
                #expect(!(try Self.isGuestRefusal(name)))
                #expect(name.status == 200)
                #expect(!(try Self.isGuestRefusal(deletion)))
                #expect(!(try Self.isGuestRefusal(peek)))
                #expect(memberAvatar.status == 200)
                #expect(before == 3)
                #expect(try Self.isGuestRefusal(deletionOn115))
                #expect(after == 4)
            }
        }
    }

    /// Whether `response` is the rule's refusal.
    private static func isGuestRefusal(_ response: RawJSONResponse) throws -> Bool {
        guard response.status == 403 else {
            return false
        }
        return (try? response.document().root.decode(String.self, at: "errcode")) == "M_GUEST_ACCESS_FORBIDDEN"
    }

    /// A path segment of `text`.
    private static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }
}
