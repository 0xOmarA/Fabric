import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// A second device of Fabric's user, logged in at tuwunel with the user's password: a device Fabric did not create,
/// which BB-A26's scenario (`ParkedSecurityHeadSystemTests`) has Fabric delete. It never runs Fabric code. The PN
/// suites on `HostRig` read elsewhere through `RigClient` instead.
struct SecondSession: Sendable {
    /// The user with this session's device and token.
    let account: TestAccount

    /// Logs a new device of `user` in.
    static func login(_ user: TestAccount, in scenario: SystemScenario) async throws -> SecondSession {
        let response = try await scenario.instance.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(user.userID.rawValue)],
                    "password": .string(user.password), "initial_device_display_name": "second session",
                ]),
            as: nil
        ).requiring(status: 200..<300, path: "login")
        let root = try response.document().root
        let account = TestAccount(
            userID: user.userID, deviceID: try root.decode(DeviceId.self, at: "device_id"), accessToken: try root.decode(String.self, at: "access_token"),
            password: user.password)
        return SecondSession(account: account)
    }
}
