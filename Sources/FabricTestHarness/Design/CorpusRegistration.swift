package import FabricCore
internal import FabricJSON
internal import Foundation

/// The design corpus's raw account operations (DESIGN.md 5.2 row 1, "harness registration (raw UIA)"): users with the
/// localparts the corpus names, their display names, and the device-key query that tells the corpus when Fabric's
/// device can receive room keys. None of this goes through Fabric: the harness speaks the protocol itself.
package enum CorpusRegistration {
    /// Registers `localpart` with a new password by raw two-step UIA with the instance's registration token.
    package static func register(localpart: String, on instance: TuwunelInstance) async throws(HarnessFailure) -> TestAccount {
        try await RawUIARegistration(http: HarnessHTTP(baseURL: instance.serverURL), registrationToken: instance.registrationToken)
            .register(localpart: localpart, password: "pw-\(UUID().uuidString.lowercased())")
    }

    /// Sets `account`'s display name.
    package static func setDisplayName(_ name: String, of account: TestAccount, on instance: TuwunelInstance) async throws(HarnessFailure) {
        let path = "/_matrix/client/v3/profile/\(Self.escaped(account.userID.rawValue))/displayname"
        _ = try await instance.request(RawAdminRequest(method: .put, path: path, body: ["displayname": .string(name)]), as: account)
            .requiring(status: 200..<300, path: path)
    }

    /// Whether the server holds device keys of `device` of `user`, asked as `asker`.
    package static func hasDeviceKeys(of user: UserId, device: DeviceId, asking asker: TestAccount, on instance: TuwunelInstance) async throws(HarnessFailure)
        -> Bool
    {
        let path = "/_matrix/client/v3/keys/query"
        let answer = try await instance.request(
            RawAdminRequest(method: .post, path: path, body: ["device_keys": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(user.rawValue), value: [])]))]),
            as: asker
        ).requiring(status: 200..<300, path: path)
        do {
            let devices = try answer.document().root.member("device_keys")[JSONKey(user.rawValue)]
            return devices?[JSONKey(device.rawValue)] != nil
        } catch {
            throw .malformed(what: "keys/query answer", reason: "\(error)")
        }
    }

    /// `text` percent-escaped for one path segment.
    static func escaped(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? text
    }
}
