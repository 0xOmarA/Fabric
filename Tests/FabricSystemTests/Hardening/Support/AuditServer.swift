import FabricAPI
import FabricCore
import FabricJSON
import FabricTestServer
import Foundation
import Synchronization

/// The password sign-in and token refresh of the secrets audit on a `HostRig`'s server (EI 1.9, 1.10; BB-A17), which
/// `ServerModel` does not serve: no `.well-known` (404) and no password reset for a signed-out user (the sign-in page's
/// probe of `POST /account/password`, 404), `GET /login` offers the password method, `POST /login` with the user's password signs
/// a new device of the user in with a refresh token, and each `POST /refresh` with the newest refresh token replaces the
/// device's access token (`ServerModel.signInAgain`, which revokes the old one) and hands out a new refresh token. Every
/// access token has `lifetime`, so the owner refreshes it proactively at half of it on the rig's clocks. Every token
/// handed out is kept: none may ever reach a log.
final class AuditServer: Sendable {
    /// The user's password, the one secret the user types.
    let password = "audit-password-\(UUID().uuidString.lowercased())"
    /// The lifetime of every access token (`expires_in_ms`).
    let lifetime = Duration.seconds(60)
    /// The user registered at the server.
    let user: ModelAccount
    /// The device signed in so far and every token handed out.
    private let ledger = AuditLedger()

    /// Registers `localpart` at `rig`'s model, answers the discovery endpoints `ServerModel` has no route for, and adds
    /// the login and refresh routes.
    init(on server: MemoryHomeserver, model: ServerModel, localpart: String) throws {
        user = try model.registerUser(localpart)
        let user = user
        let password = password
        let lifetime = Int64(lifetime / .milliseconds(1))
        let ledger = ledger
        server.answerAlways(
            RequestPattern(.get, "/.well-known/matrix/client"), with: .response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "No .well-known")))
        server.answerAlways(
            RequestPattern(.post, "/_matrix/client/v3/account/password"),
            with: .response(.matrixError(status: 404, errcode: "M_UNRECOGNIZED", message: "Unrecognized request")))
        server.answerAlways(
            RequestPattern(.get, "/_matrix/client/v3/login"), with: .response(.ok(["flows": [["type": "m.login.password"]]])))
        server.addRoute(
            MemoryRoute("audit.login", serving: RequestPattern(.post, "/_matrix/client/v3/login")) { request, _ in
                guard case .parsed(let document) = request.body.json, (try? document.root.decode(String.self, at: "password")) == password else {
                    return .answer(.response(.matrixError(status: 403, errcode: "M_FORBIDDEN", message: "Invalid password")))
                }
                guard let device = try? model.addDevice(for: user) else {
                    return .answer(.response(.matrixError(status: 500, errcode: "M_UNKNOWN", message: "no device")))
                }
                let refresh = ledger.state.withLock { $0.signedIn(device) }
                return .answer(.response(.ok(Self.tokens(of: device, refresh: refresh, lifetime: lifetime))))
            })
        server.addRoute(
            MemoryRoute("audit.refresh", serving: RequestPattern(.post, "/_matrix/client/v3/refresh")) { request, _ in
                guard case .parsed(let document) = request.body.json, let presented = try? document.root.decode(String.self, at: "refresh_token"),
                    let current = ledger.state.withLock({ $0.device(refreshedBy: presented) }), let renewed = try? model.signInAgain(current)
                else {
                    return .answer(.response(.matrixError(status: 401, errcode: "M_UNKNOWN_TOKEN", message: "Unknown refresh token")))
                }
                let refresh = ledger.state.withLock { $0.refreshed(renewed) }
                return .answer(.response(.ok(Self.tokens(of: renewed, refresh: refresh, lifetime: lifetime))))
            })
    }

    /// The device the password sign-in created, once it happened.
    var device: ModelAccount? {
        ledger.state.withLock { $0.device }
    }

    /// How many refreshes the server answered.
    var refreshes: Int {
        ledger.state.withLock { $0.refreshes }
    }

    /// Every access and refresh token handed out, the login's first.
    var issuedTokens: [String] {
        ledger.state.withLock { $0.issued }
    }

    /// The answer of a login or a refresh.
    private static func tokens(of device: ModelAccount, refresh: String, lifetime: Int64) -> JSONValue {
        [
            "user_id": .string(device.userId.rawValue), "device_id": .string(device.deviceId.rawValue),
            "access_token": .string(device.accessToken.revealForAuthorizationHeader()), "refresh_token": .string(refresh),
            "expires_in_ms": .number(JSONNumber(lifetime)),
        ]
    }
}

/// `AuditServer`'s state behind a lock its routes share.
private final class AuditLedger: Sendable {
    /// The state.
    let state = Mutex(AuditServerState())
}

/// What `AuditServer` handed out.
private struct AuditServerState: Sendable {
    /// The signed-in device with its current access token.
    var device: ModelAccount?
    /// The refresh token `POST /refresh` takes.
    var refreshToken: String?
    /// Refreshes answered.
    var refreshes = 0
    /// Every token handed out.
    var issued: [String] = []

    /// Notes the login of `device`; returns its refresh token.
    mutating func signedIn(_ device: ModelAccount) -> String {
        self.device = device
        return handOut(device)
    }

    /// The device `presented` refreshes: the signed-in one when it is the newest refresh token.
    func device(refreshedBy presented: String) -> ModelAccount? {
        presented == refreshToken ? device : nil
    }

    /// Notes the refresh that gave `device` a new access token; returns its new refresh token.
    mutating func refreshed(_ device: ModelAccount) -> String {
        self.device = device
        refreshes += 1
        return handOut(device)
    }

    /// Records `device`'s access token and a new refresh token, which it returns.
    private mutating func handOut(_ device: ModelAccount) -> String {
        let refresh = "audit-refresh-\(UUID().uuidString.lowercased())"
        refreshToken = refresh
        issued += [device.accessToken.revealForAuthorizationHeader(), refresh]
        return refresh
    }
}
