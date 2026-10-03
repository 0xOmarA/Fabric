package import FabricCore
import FabricProtocol
package import Foundation

/// One OAuth authorisation code attempt. Not copyable: the code exchange consumes it, so a second callback
/// (double click, duplicate redirect) can never exchange a code twice (A6).
package struct AuthorizationAttempt: ~Copyable, Sendable {
    /// Random `state`, 32 URL-safe characters.
    package let state: OAuthState
    /// PKCE verifier, 64 URL-safe characters; the challenge is S256.
    package let verifier: PKCEVerifier
    /// Client-generated device ID carried in the `urn:matrix:client:device:` scope.
    package let deviceId: DeviceId
    /// The authorisation URL to open.
    package let url: URL
    /// The client ID of the registration.
    package let clientId: String
    /// The redirect URI the callback must come back to.
    package let redirectURI: String

    /// Starts an attempt with fresh random values from the system generator.
    package static func begin(
        metadata: AuthServerMetadata, clientId: String, redirectURI: String, deviceId: DeviceId,
        intent: AuthorizationIntent
    ) throws(AuthorizationAttemptError) -> AuthorizationAttempt {
        var generator = SystemRandomNumberGenerator()
        return try begin(
            metadata: metadata, clientId: clientId, redirectURI: redirectURI, deviceId: deviceId, intent: intent,
            using: &generator)
    }

    /// Starts an attempt drawing `state` and the verifier from `generator`, so tests can fix them.
    package static func begin(
        metadata: AuthServerMetadata, clientId: String, redirectURI: String, deviceId: DeviceId,
        intent: AuthorizationIntent, using generator: inout some RandomNumberGenerator
    ) throws(AuthorizationAttemptError) -> AuthorizationAttempt {
        if intent == .signUp && !metadata.supportsRegistrationPrompt {
            throw .signUpNotOffered
        }
        let state = OAuthState(URLSafeText.random(count: 32, using: &generator))
        guard let verifier = PKCEVerifier(URLSafeText.random(count: 64, using: &generator)) else {
            throw .unbuildableURL
        }
        let scope = OAuthScope.matrix(deviceId: deviceId)
        let items: [QueryItem] =
            [
                QueryItem(name: "response_type", value: "code"),
                QueryItem(name: "client_id", value: clientId),
                QueryItem(name: "redirect_uri", value: redirectURI),
                QueryItem(name: "scope", value: scope),
                QueryItem(name: "state", value: state.text),
                QueryItem(name: "code_challenge", value: verifier.challenge),
                QueryItem(name: "code_challenge_method", value: "S256"),
                QueryItem(name: "response_mode", value: "query"),
            ] + (intent == .signUp ? [QueryItem(name: "prompt", value: "create")] : [])
        let base = metadata.authorizationEndpoint.text
        let separator = base.contains("?") ? "&" : "?"
        guard let url = URL(string: base + separator + items.map(\.encoded).joined(separator: "&")) else {
            throw .unbuildableURL
        }
        return AuthorizationAttempt(
            state: state, verifier: verifier, deviceId: deviceId, url: url, clientId: clientId, redirectURI: redirectURI)
    }

    /// Reads the redirect the browser session came back with. A callback that is not for this attempt's
    /// redirect URI or carries no `state` is `malformed`; a different `state` is `stateMismatch` and is
    /// ignored by the caller, which keeps waiting.
    package borrowing func interpret(callback: URL) -> AuthorizationCallback {
        guard let components = URLComponents(url: callback, resolvingAgainstBaseURL: false),
            Self.redirectBase(of: callback.absoluteString) == Self.redirectBase(of: redirectURI)
        else {
            return .malformed
        }
        let items = components.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard let returnedState = value("state") else {
            return .malformed
        }
        guard returnedState == state.text else {
            return .stateMismatch
        }
        if let error = value("error") {
            return .denied(OAuthErrorCode(wireValue: error))
        }
        guard let code = value("code"), !code.isEmpty else {
            return .malformed
        }
        return .code(AuthorizationCode(code))
    }

    /// The token request that exchanges `code`, consuming the attempt so the exchange happens at most once.
    package consuming func tokenRequest(exchanging code: AuthorizationCode) -> OAuthTokenRequest {
        OAuthTokenRequest(
            clientId: clientId, grant: .authorizationCode(code: code, redirectURI: redirectURI, verifier: verifier))
    }

    /// The URI without query and fragment, for comparing a callback with the registered redirect.
    private static func redirectBase(of text: String) -> Substring {
        text.prefix { $0 != "?" && $0 != "#" }
    }

    /// An attempt of the given parts.
    private init(state: OAuthState, verifier: PKCEVerifier, deviceId: DeviceId, url: URL, clientId: String, redirectURI: String) {
        self.state = state
        self.verifier = verifier
        self.deviceId = deviceId
        self.url = url
        self.clientId = clientId
        self.redirectURI = redirectURI
    }
}

/// Whether the user signs in or creates an account.
package enum AuthorizationIntent: Sendable, Hashable {
    /// The user has an account.
    case signIn
    /// The user wants a new account (`prompt=create`).
    case signUp
}

/// Why an attempt could not start.
package enum AuthorizationAttemptError: Error, Sendable, Hashable {
    /// The server does not support `prompt=create`.
    case signUpNotOffered
    /// The authorisation URL could not be assembled.
    case unbuildableURL
}

/// The parsed redirect.
package enum AuthorizationCallback: Sendable, Equatable {
    /// A code for this attempt.
    case code(AuthorizationCode)
    /// The server or user denied.
    case denied(OAuthErrorCode)
    /// `state` differed from the attempt's; the callback is ignored.
    case stateMismatch
    /// Not a callback Fabric understands.
    case malformed
}

/// The scope strings of the Matrix OAuth profile.
package enum OAuthScope {
    /// `urn:matrix:client:api:* urn:matrix:client:device:<id>`: no `openid`, so the local clock is never
    /// consulted during sign-in (A6).
    package static func matrix(deviceId: DeviceId) -> String {
        "urn:matrix:client:api:* urn:matrix:client:device:\(deviceId.rawValue)"
    }
}

/// Random text from the URL-safe alphabet.
enum URLSafeText {
    /// The alphabet `A-Z a-z 0-9 - _`.
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)

    /// `count` characters drawn uniformly from the alphabet.
    static func random(count: Int, using generator: inout some RandomNumberGenerator) -> String {
        String(decoding: (0..<count).map { _ in alphabet.randomElement(using: &generator) ?? UInt8(ascii: "A") }, as: UTF8.self)
    }
}
