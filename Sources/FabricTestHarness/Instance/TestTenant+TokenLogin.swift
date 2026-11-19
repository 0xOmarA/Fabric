internal import FabricCore
internal import FabricJSON
internal import Foundation

extension TestTenant {
    /// Signs in straight at the server with a login token (`m.login.token`), as a person's other device does after a
    /// single sign-on: the session the answer names, with no password (an account that signs in through its identity
    /// provider has none). The token comes from the server's own single sign-on callback.
    ///
    /// ```swift
    /// let phone = try await tenant.signIn(loginToken: token, deviceName: "Ada's phone")
    /// ```
    package func signIn(loginToken token: String, deviceName: String) async throws(HarnessFailure) -> TestAccount {
        let path = "/_matrix/client/v3/login"
        let body: JSONValue = ["type": "m.login.token", "token": .string(token), "initial_device_display_name": .string(deviceName)]
        let answer = try await request(RawAdminRequest(method: .post, path: path, body: body), as: nil).requiring(status: 200..<300, path: path)
        do {
            let root = try answer.document().root
            return TestAccount(
                userID: try UserId(try root.member("user_id").string()), deviceID: try DeviceId(try root.member("device_id").string()),
                accessToken: try root.member("access_token").string(), password: "")
        } catch let failure as HarnessFailure {
            throw failure
        } catch {
            /* JSONDecodingError or IdentifierError: the answer is not a login answer. */
            throw .malformed(what: "login response", reason: "\(error)")
        }
    }
}
