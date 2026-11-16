package import FabricCore
internal import FabricJSON
package import Foundation

/// The stand-in OpenID Connect identity provider of the sign-in tests: `Tests/Peers/sso/identity_provider.py`, a local
/// "Google" that is not Google and never contacts it (docs: the script's own header).
///
/// tuwunel is configured with it as an upstream identity provider (`SSOSupport.standIn`), as a company server is
/// configured with Google, so everything the homeserver does is real: it discovers the provider, redirects the browser
/// to its account chooser, exchanges the code with the client secret and the PKCE verifier, reads the user from
/// `userinfo`, registers the Matrix account, mints the login token (legacy single sign-on) or the authorisation code
/// (its OAuth server, `OAuthSupport.brokered`), and checks the token Fabric sends back. Only the identity provider and
/// the person choosing an account on its page are stand-ins: a test's browser submits the page's form
/// (`StandInBrowser`), the real-bundle row presses its button through Accessibility.
///
/// One process serves the whole test process (`shared()`), each provider an issuer of its own path, so a farm server
/// whose configuration names the shared provider is shared by every test of that configuration. A test signs in as an
/// account of its own (`addAccount`), so tests on one server never sign in as each other's users.
///
/// ```swift
/// let google = try await StandInIdentityProvider.shared()
/// let configuration = try await google.configuration(providers: [.google])
/// try await google.addAccount(ada, to: .google)
/// ```
package final class StandInIdentityProvider: Sendable {
    /// The JSON-line connection to the process.
    private let peer: JSONLinePeer
    /// `http://127.0.0.1:<port>`, the base every issuer's URL extends.
    package let baseURL: URL

    /// A provider speaking to the launched process `peer`, listening at `baseURL`.
    private init(peer: JSONLinePeer, baseURL: URL) {
        self.peer = peer
        self.baseURL = baseURL
    }

    /// How the process ended; `nil` while it runs.
    package var exit: ProcessExit? {
        peer.process.exit
    }

    /// Launches a provider of its own and returns once it listens.
    package static func launch() async throws(HarnessFailure) -> StandInIdentityProvider {
        let peer = try await PythonPeer.launch(name: "identity-provider", script: "sso/identity_provider.py")
        do throws(HarnessFailure) {
            let ready = try await peer.waitForEvent(named: "ready")
            let base = try decoded("ready event") { () throws(JSONDecodingError) -> String in try ready.data.decode(String.self, at: "base") }
            guard let url = URL(string: base) else {
                throw .malformed(what: "ready event", reason: "base \(base) is not a URL")
            }
            return StandInIdentityProvider(peer: peer, baseURL: url)
        } catch {
            await peer.stop()
            throw error
        }
    }

    /// The provider this test process shares, launched by its first caller; one that died is replaced by the next.
    package static func shared() async throws(HarnessFailure) -> StandInIdentityProvider {
        try await SharedIdentityProvider.instance.provider()
    }

    /// Adds `provider`'s issuer and its client for tuwunel (both idempotent) and returns the issuer URL tuwunel's
    /// configuration names.
    package func prepare(_ provider: StandInProvider) async throws(HarnessFailure) -> URL {
        let result = try await peer.send("add_issuer", ["issuer": .string(provider.issuer), "title": .string(provider.name)])
        let issuer = try Self.decoded("add_issuer result") { () throws(JSONDecodingError) -> String in try result.decode(String.self, at: "issuer") }
        guard let url = URL(string: issuer) else {
            throw .malformed(what: "add_issuer result", reason: "issuer \(issuer) is not a URL")
        }
        _ = try await peer.send(
            "add_client",
            ["issuer": .string(provider.issuer), "client_id": .string(provider.clientID), "client_secret": .string(provider.clientSecret)])
        return url
    }

    /// The server configuration whose `m.login.sso` lists `providers` (in order, the first the default), each a client of
    /// this provider: legacy single sign-on, with the password login when `password` offers it, and tuwunel's OAuth server
    /// brokering to the default provider when `oauth` is `.brokered`. tuwunel's callback URL names its own address, so the
    /// port is reserved before it starts.
    package func configuration(
        providers: [StandInProvider], password: PasswordLogin = .offered, oauth: OAuthSupport = .disabled
    ) async throws(HarnessFailure) -> ServerConfiguration {
        var configured: [StandInProviderSettings] = []
        for provider in providers {
            configured.append(StandInProviderSettings(provider: provider, issuer: try await prepare(provider)))
        }
        return ServerConfiguration(listening: .reserved, oauth: oauth, sso: .standIn(StandInSSO(providers: configured, password: password)))
    }

    /// Adds `account` to the account chooser of `provider`'s issuer.
    package func addAccount(_ account: StandInAccount, to provider: StandInProvider) async throws(HarnessFailure) {
        var arguments: JSONObject = [
            "issuer": .string(provider.issuer), "sub": .string(account.subject), "email": .string(account.email), "name": .string(account.name),
            "given_name": .string(account.givenName), "family_name": .string(account.familyName),
        ]
        arguments["email_verified"] = .bool(true)
        _ = try await peer.send("add_account", .object(arguments))
    }

    /// Makes `issuer` (added if new) answer every authorization request with the authorisation server's refusal `error`
    /// (an RFC 6749 4.1.2.1 code such as `temporarily_unavailable`), redirecting to the request's `redirect_uri` with the
    /// error and the request's own `state`, as MAS does; `nil` ends it. Returns the issuer's authorization endpoint, which
    /// a test puts in a server's metadata (a proxy rewrite) so an OAuth sign-in's browser meets the refusal.
    package func answerAuthorize(on issuer: String, with error: String?, description: String? = nil) async throws(HarnessFailure) -> URL {
        let added = try await peer.send("add_issuer", ["issuer": .string(issuer), "title": .string(issuer)])
        let base = try Self.decoded("add_issuer result") { () throws(JSONDecodingError) -> String in try added.decode(String.self, at: "issuer") }
        var arguments: JSONObject = ["issuer": .string(issuer)]
        if let error {
            arguments["error"] = .string(error)
        }
        if let description {
            arguments["description"] = .string(description)
        }
        _ = try await peer.send("answer_authorize", .object(arguments))
        guard let url = URL(string: "\(base)/authorize") else {
            throw .malformed(what: "add_issuer result", reason: "issuer \(base) is not a URL")
        }
        return url
    }

    /// The requests the provider answered, from position `since` of its log on, and the position after them.
    package func log(since: Int = 0) async throws(HarnessFailure) -> (entries: [StandInRequest], next: Int) {
        let result = try await peer.send("log", ["since": .number(JSONNumber(since))])
        return try Self.decoded("log result") { () throws(JSONDecodingError) -> ([StandInRequest], Int) in
            let entries = try result.member("entries").elements().map { entry throws(JSONDecodingError) -> StandInRequest in
                StandInRequest(
                    method: try entry.decode(String.self, at: "method"), issuer: try entry.decode(String.self, at: "issuer"),
                    endpoint: try entry.decode(String.self, at: "endpoint"), status: try entry.decode(Int.self, at: "status"),
                    error: try? entry.decode(String.self, at: "error"))
            }
            return (entries, try result.decode(Int.self, at: "next"))
        }
    }

    /// Ends the process.
    package func stop() async {
        await peer.stop()
    }

    /// `body`'s value, or `HarnessFailure.malformed` naming `what` when the answer has another shape.
    private static func decoded<Value>(_ what: String, _ body: () throws(JSONDecodingError) -> Value) throws(HarnessFailure) -> Value {
        do {
            return try body()
        } catch {
            throw .malformed(what: what, reason: "\(error)")
        }
    }
}

/// One identity provider the stand-in serves and a homeserver lists: its issuer path, the name the server shows, its brand
/// and the client the homeserver is registered as.
package struct StandInProvider: Sendable, Hashable {
    /// The issuer's path segment at the stand-in.
    package let issuer: String
    /// The name `m.login.sso` lists and the provider's page shows ("Google").
    package let name: String
    /// The `brand` `m.login.sso` lists. tuwunel adds no defaults for a brand whose issuer is configured.
    package let brand: String
    /// The client ID the homeserver is registered with, which tuwunel also uses as the provider ID.
    package let clientID: String
    /// The client secret.
    package let clientSecret: String

    /// A provider of these values.
    package init(issuer: String, name: String, brand: String, clientID: String, clientSecret: String) {
        self.issuer = issuer
        self.name = name
        self.brand = brand
        self.clientID = clientID
        self.clientSecret = clientSecret
    }

    /// The stand-in for Google, as a company server lists it: name "Google", brand `google`.
    package static let google = StandInProvider(
        issuer: "google", name: "Google", brand: "google", clientID: "fabric-google", clientSecret: "stand-in-google-secret")
    /// A second provider, for a server that lists several.
    package static let workDirectory = StandInProvider(
        issuer: "work", name: "Work Directory", brand: "keycloak", clientID: "fabric-work", clientSecret: "stand-in-work-secret")
}

/// One provider of a stand-in single sign-on configuration, with the issuer URL the stand-in gave it.
package struct StandInProviderSettings: Sendable, Hashable {
    /// The provider.
    package let provider: StandInProvider
    /// Its issuer URL at the stand-in.
    package let issuer: URL
}

/// A server's single sign-on through the stand-in provider (`SSOSupport.standIn`).
package struct StandInSSO: Sendable, Hashable {
    /// The providers `m.login.sso` lists, in order; the first is the default.
    package let providers: [StandInProviderSettings]
    /// Whether `m.login.password` is offered beside it.
    package let password: PasswordLogin
}

/// Whether a server offers the password login (`login_with_password`).
package enum PasswordLogin: Sendable, Hashable {
    /// `m.login.password` is listed.
    case offered
    /// Only the other methods are: a server that signs in through single sign-on alone.
    case notOffered
}

/// An account of the stand-in provider: the claims its `userinfo` answers, shaped like Google's (no username claim, so
/// tuwunel names the Matrix user after the email's local part).
package struct StandInAccount: Sendable, Hashable {
    /// `sub`, the provider's stable ID of the person.
    package let subject: String
    /// `email`.
    package let email: String
    /// `given_name`.
    package let givenName: String
    /// `family_name`.
    package let familyName: String

    /// An account of these values.
    package init(subject: String, email: String, givenName: String, familyName: String) {
        self.subject = subject
        self.email = email
        self.givenName = givenName
        self.familyName = familyName
    }

    /// An account whose email local part, and so whose Matrix user on `serverName`, is `localpart`.
    package static func named(_ localpart: String, givenName: String = "Ada", familyName: String = "Lovelace") -> StandInAccount {
        StandInAccount(
            subject: "sub-\(localpart)", email: "\(localpart)@example.test", givenName: givenName, familyName: familyName)
    }

    /// `name`, the full name the account chooser shows ("Continue as Ada Lovelace").
    package var name: String {
        "\(givenName) \(familyName)"
    }

    /// The Matrix user tuwunel registers for the account on a server named `serverName`: the email's local part.
    package func userID(on serverName: String) -> String {
        "@\(email.prefix { $0 != "@" }.lowercased()):\(serverName)"
    }

    /// `userID(on:)` as a Matrix user ID, for a test to invite or compare with.
    package func matrixUser(on serverName: String) throws(HarnessFailure) -> UserId {
        do throws(IdentifierError) {
            return try UserId(userID(on: serverName))
        } catch {
            throw .malformed(what: "stand-in account user ID", reason: "\(error)")
        }
    }
}

/// One request the stand-in answered.
package struct StandInRequest: Sendable, Equatable {
    /// `GET` or `POST`.
    package let method: String
    /// The issuer's path segment.
    package let issuer: String
    /// `discovery`, `authorize`, `decide`, `token`, `userinfo` or `jwks`.
    package let endpoint: String
    /// The status it answered.
    package let status: Int
    /// The OAuth error it answered, if any.
    package let error: String?
}

/// The test process's one stand-in provider.
private actor SharedIdentityProvider {
    /// The process-wide instance.
    static let instance = SharedIdentityProvider()

    /// The launch, running or finished, of the current provider.
    private var launch: Task<Result<StandInIdentityProvider, HarnessFailure>, Never>?

    /// The running provider, launched now when there is none or the last one died.
    func provider() async throws(HarnessFailure) -> StandInIdentityProvider {
        let first = startedLaunch()
        switch await first.value {
        case .success(let provider) where provider.exit == nil:
            return provider
        case .success:
            forget(first)
            return try await startedLaunch().value.get()
        case .failure(let error):
            forget(first)
            throw error
        }
    }

    /// The current launch, started now when there is none.
    private func startedLaunch() -> Task<Result<StandInIdentityProvider, HarnessFailure>, Never> {
        if let launch {
            return launch
        }
        let started = Task { () async -> Result<StandInIdentityProvider, HarnessFailure> in
            do throws(HarnessFailure) {
                return .success(try await StandInIdentityProvider.launch())
            } catch {
                return .failure(error)
            }
        }
        launch = started
        return started
    }

    /// Drops `finished` unless a newer launch already replaced it.
    private func forget(_ finished: Task<Result<StandInIdentityProvider, HarnessFailure>, Never>) {
        if launch == finished {
            launch = nil
        }
    }
}
