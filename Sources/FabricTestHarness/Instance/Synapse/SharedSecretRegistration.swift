internal import CryptoKit
internal import FabricCore
internal import FabricJSON
internal import Foundation

/// Registration through Synapse's shared secret (`/_synapse/admin/v1/register`), the way an operator makes accounts:
/// no user-interactive authentication, no registration rate limit, and the server needs no open registration.
///
/// Step one fetches a nonce; step two sends the user with `mac`, the hex HMAC-SHA1 under the shared secret of
/// `nonce NUL username NUL password NUL ("admin" | "notadmin")`.
struct SharedSecretRegistration: Sendable {
    /// The server to register on.
    let http: HarnessHTTP
    /// The `registration_shared_secret` of its configuration.
    let sharedSecret: String

    /// The endpoint.
    private static let path = "/_synapse/admin/v1/register"

    /// Whether the account is a server admin.
    enum Role: String, Sendable {
        /// A server admin, who may use the admin API.
        case admin
        /// An ordinary user.
        case notadmin
    }

    /// Registers `localpart` with `password` as `role` and returns the account.
    func register(localpart: String, password: String, role: Role = .notadmin) async throws(HarnessFailure) -> TestAccount {
        let challenge = try await http.send(RawAdminRequest(method: .get, path: Self.path)).requiring(status: 200..<300, path: Self.path)
        let nonce: String
        do {
            nonce = try challenge.document().root.decode(String.self, at: "nonce")
        } catch {
            throw .malformed(what: "the shared-secret registration nonce", reason: "\(error)")
        }
        let answer = try await http.send(
            RawAdminRequest(
                method: .post, path: Self.path,
                body: [
                    "nonce": .string(nonce), "username": .string(localpart), "password": .string(password),
                    "admin": .bool(role == .admin),
                    "mac": .string(Self.mac(secret: sharedSecret, parts: [nonce, localpart, password, role.rawValue])),
                ])
        ).requiring(status: 200..<300, path: Self.path)
        do {
            let root = try answer.document().root
            return TestAccount(
                userID: try root.decode(UserId.self, at: "user_id"), deviceID: try root.decode(DeviceId.self, at: "device_id"),
                accessToken: try root.decode(String.self, at: "access_token"), password: password)
        } catch {
            /* JSONDecodingError or the HarnessFailure of an unparsable body: not a registration answer. */
            throw .malformed(what: "shared-secret registration response", reason: "\(error)")
        }
    }

    /// The hex HMAC-SHA1 under `secret` of `parts` joined by NUL.
    static func mac(secret: String, parts: [String]) -> String {
        let message = Array(parts.joined(separator: "\u{0}").utf8)
        let code = Array(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: SymmetricKey(data: Array(secret.utf8))))
        return code.map { byte in (byte < 16 ? "0" : "") + String(byte, radix: 16) }.joined()
    }
}
