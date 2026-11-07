import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// Reads a member makes of a room on a tuwunel instance, for the integration tests that still run guests there
/// (`RoomCapabilitiesIntegrationTests`). The guest behaviour this file's tests held runs in process: `GuestRemovalTests`
/// of FabricRuntimeTests and the `Guest*Tests` of this folder on `LifecycleMac`.
enum GuestRooms {
    /// The membership `user`'s member event states in `room`, read by `member`.
    static func membership(of user: UserId, in room: RoomId, as member: TestAccount, scenario: GuestScenario) async throws -> String {
        let response = try await scenario.instance.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(encoded(room.rawValue))/state/m.room.member/\(encoded(user.rawValue))"),
            as: member)
        return (try? response.document().root.decode(String.self, at: "membership")) ?? "status \(response.status)"
    }

    /// A path segment.
    static func encoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? text
    }
}
