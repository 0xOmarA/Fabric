internal import FabricJSON
internal import Foundation

/// What a legacy SSO variant needs around its server (ES 1.13.1): the OAuth client the upstream instance knows the
/// broker by, and the relay that carries the upstream's redirect to the broker's callback.
///
/// tuwunel's SSO callback path ends in the provider ID, which is the OAuth client ID, and tuwunel's dynamic client
/// registration derives the client ID from a hash of the registration, redirect URIs included, so no callback URL
/// can name its own client. The upstream therefore registers the fixed loopback callback
/// `http://127.0.0.1/_fabric/sso/callback` (a native client, whose loopback redirect may take any port, RFC 8252
/// 7.3), and the relay, a listener of the test process's shared proxy host (`ProxyHost.shared()`), routes that path to
/// the broker's `/login/sso/callback/{client ID}` once the broker runs: the job a deployment's reverse proxy or a
/// statically registered client does. The relay only forwards, so it runs on the real clock and costs a command to
/// open, not a process.
struct SSOBroker: Sendable {
    /// The fixed path the upstream redirects the browser to.
    static let callbackPath = "/_fabric/sso/callback"
    /// The redirect URI registered with the upstream: the callback path on loopback, without a port.
    private static let registeredRedirect = "http://127.0.0.1\(callbackPath)"

    /// The relay in front of the broker's callback.
    let relay: FaultProxy
    /// What the broker's configuration names.
    let settings: IdentityProviderSettings

    /// Registers the broker's client with `issuer` and starts the relay; the broker is not running yet.
    static func prepare(issuer: URL) async throws(HarnessFailure) -> SSOBroker {
        let clientID = try await register(with: issuer)
        let relay = try await ProxyHost.shared().open(upstream: issuer, clock: .real)
        return SSOBroker(
            relay: relay,
            settings: IdentityProviderSettings(
                issuer: issuer, clientID: clientID, callback: relay.url.appending(path: callbackPath)))
    }

    /// Routes the relay's callback path to the callback of the broker at `broker`.
    func connect(to broker: URL) async throws(HarnessFailure) {
        let callback = broker.appending(path: "/_matrix/client/unstable/login/sso/callback/\(settings.clientID)")
        try await relay.addRule(.exactPath(Self.callbackPath), .forward(to: callback))
    }

    /// Closes the relay's listener.
    func stop() async {
        await relay.stop()
    }

    /// Registers the broker as a public native client of `issuer` (RFC 7591) and returns its client ID. tuwunel
    /// demands both grant types and an `https` client URI even of a client that only uses the code grant.
    private static func register(with issuer: URL) async throws(HarnessFailure) -> String {
        let path = "/_tuwunel/oidc/registration"
        let response = try await HarnessHTTP(baseURL: issuer).send(
            RawAdminRequest(
                method: .post, path: path,
                body: [
                    "redirect_uris": .array([.string(registeredRedirect)]),
                    "client_name": "Fabric test SSO broker",
                    "client_uri": "https://fabric.test",
                    "application_type": "native",
                    "token_endpoint_auth_method": "none",
                    "grant_types": .array(["authorization_code", "refresh_token"]),
                    "response_types": .array(["code"]),
                ])
        ).requiring(status: 200..<300, path: path)
        do {
            return try response.document().root.decode(String.self, at: "client_id")
        } catch {
            /* JSONDecodingError or the HarnessFailure of an unparsable body: the answer is not RFC 7591's. */
            throw .malformed(what: "client registration", reason: "\(error)")
        }
    }
}

/// The identity provider a legacy SSO server brokers to, as its configuration names it.
struct IdentityProviderSettings: Sendable, Equatable {
    /// The upstream instance, which is its own OAuth issuer.
    let issuer: URL
    /// The client ID the upstream registered for the broker; tuwunel also uses it as the provider ID.
    let clientID: String
    /// Where the upstream sends the browser back: the relay's callback path.
    let callback: URL
}
