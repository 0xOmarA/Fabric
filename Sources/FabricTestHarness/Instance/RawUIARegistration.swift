internal import FabricCore
internal import FabricJSON
internal import Foundation

/// Registration by raw two-step user-interactive authentication with the instance's registration token.
///
/// Step one is an empty `POST /register`, which answers 401 with a session and the flows; step two repeats
/// the request with `auth` naming `m.login.registration_token`, the token and the session. nio's own
/// `register_with_token` fails against tuwunel, and Fabric's registration code is under test, so the harness
/// speaks the protocol itself.
struct RawUIARegistration: Sendable {
    /// The server to register on.
    let http: HarnessHTTP
    /// The registration token from the instance's configuration.
    let registrationToken: String

    /// The registration endpoint.
    private static let path = "/_matrix/client/v3/register"
    /// The UIA stage that tuwunel asks for.
    private static let stage = "m.login.registration_token"

    /// Registers `localpart` with `password` and returns the account.
    func register(localpart: String, password: String) async throws(HarnessFailure) -> TestAccount {
        let challenge = try await http.send(RawAdminRequest(method: .post, path: Self.path, body: [:]))
        guard challenge.status == 401 else {
            throw .unexpectedStatus(status: challenge.status, path: Self.path, body: String(challenge.text.prefix(500)))
        }
        let session = try Self.session(in: challenge)
        let answer = try await http.send(
            RawAdminRequest(
                method: .post, path: Self.path,
                body: [
                    "username": .string(localpart),
                    "password": .string(password),
                    "initial_device_display_name": "Fabric test device",
                    "auth": ["type": .string(Self.stage), "token": .string(registrationToken), "session": .string(session)],
                ])
        ).requiring(status: 200..<300, path: Self.path)
        return try Self.account(from: answer, password: password)
    }

    /// The session of a UIA challenge, which must offer the registration-token stage.
    private static func session(in challenge: RawJSONResponse) throws(HarnessFailure) -> String {
        do {
            let root = try challenge.document().root
            let offersStage = try root.member("flows").elements().contains { flow in
                (try? flow.member("stages").elements().contains { (try? $0.string()) == stage }) ?? false
            }
            guard offersStage else {
                throw HarnessFailure.malformed(what: "UIA flows", reason: "no \(stage) stage in \(challenge.text.prefix(200))")
            }
            return try root.member("session").string()
        } catch let failure as HarnessFailure {
            throw failure
        } catch {
            /* JSONDecodingError: the challenge is not the shape the spec describes. */
            throw .malformed(what: "UIA challenge", reason: "\(error)")
        }
    }

    /// The account described by a registration response.
    private static func account(from response: RawJSONResponse, password: String) throws(HarnessFailure) -> TestAccount {
        do {
            let root = try response.document().root
            return TestAccount(
                userID: try UserId(try root.member("user_id").string()),
                deviceID: try DeviceId(try root.member("device_id").string()),
                accessToken: try root.member("access_token").string(),
                password: password)
        } catch let failure as HarnessFailure {
            throw failure
        } catch {
            /* JSONDecodingError or IdentifierError: the response is not a registration answer. */
            throw .malformed(what: "registration response", reason: "\(error)")
        }
    }
}
