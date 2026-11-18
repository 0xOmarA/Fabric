import Foundation
import Testing

import FabricCore
import FabricJSON
@testable import FabricTestHarness

/// Acceptance tests of `SynapseInstance` and the farm's shared Synapse: a working server from the template, users
/// through the shared secret, registration tokens, the single sign-on option, and nothing left behind.
struct SynapseInstanceTests {
    /// A started instance is a working Synapse: it answers `/versions`, a user registered through the shared secret
    /// authenticates as itself, the registration token it created registers through `/register`'s UIA, and the admin is
    /// a server admin of the admin API. Stopped, it no longer answers and its folder is deleted. Whether it answers is
    /// asked with alice's access token, which only this instance accepts: its port came from the Mac's shared range of
    /// short-lived ports (`PortReservation` binds port 0 and lets it go), so the moment the instance is gone another test
    /// process's server may listen there and answer an anonymous `/versions` (2026-11-17, candidate ac8234eb1f: a 200
    /// from Synapse after the stop). Any other server refuses the token.
    @Test func startedInstanceRegistersThroughSharedSecretAndTokenAndLeavesNothing() async throws {
        // Arrange
        let instance = try await SynapseInstance.start(using: await Self.ownSlot())
        let folder = instance.directory

        // Act
        let alice = try await instance.registerUser(prefix: "alice")
        let whoami = try await instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"), as: alice)
        let token = try #require(instance.registrationToken)
        let bob = try await RawUIARegistration(http: HarnessHTTP(baseURL: instance.baseURL), registrationToken: token)
            .register(localpart: "bob", password: "pw-bob")
        let adminPath = "/_synapse/admin/v2/users/\(alice.userID.rawValue)"
        let asAdmin = try await instance.adminRequest(RawAdminRequest(method: .get, path: adminPath))
        let asAlice = try await instance.request(RawAdminRequest(method: .get, path: adminPath), as: alice)
        await instance.stop()
        let afterStop = try? await instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"), as: alice)

        // Assert
        #expect(whoami.status == 200)
        #expect(try whoami.document().root.decode(String.self, at: "user_id") == alice.userID.rawValue)
        #expect(alice.userID.server.rawValue == "synapse.test")
        #expect(bob.userID.rawValue == "@bob:synapse.test")
        #expect(asAdmin.status == 200)
        #expect(asAlice.status == 403)
        #expect(afterStop?.status != 200, "\(String(describing: afterStop))")
        #expect(!FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
    }

    /// With registration closed, as a company server runs, `/register` refuses and the instance has no token; its users
    /// still come through the shared secret.
    @Test func closedRegistrationRefusesRegisterButNotTheSharedSecret() async throws {
        // Arrange
        let options = SynapseOptions(registration: .disabled)

        try await SynapseInstance.withInstance(options, using: await Self.ownSlot()) { instance in
            // Act
            let register = try await instance.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/register", body: [:]), as: nil)
            let alice = try await instance.registerUser(prefix: "alice")

            // Assert
            #expect(instance.registrationToken == nil)
            #expect(register.status == 403)
            #expect(alice.userID.server.rawValue == "synapse.test")
        }
    }

    /// The single sign-on option: Synapse configured with an OpenID Connect provider and password sign-in off offers
    /// only `m.login.sso` with that provider, and its redirect sends the browser to the provider's authorization
    /// endpoint with the client ID, the scopes and `oidcCallbackURL` as the redirect URI. Nothing listens at the
    /// provider: Synapse's fetch of its key set at start fails (logged CRITICAL, Synapse keeps running), and with the
    /// endpoints named the redirect needs nothing fetched.
    @Test func identityProviderIsOfferedAndRedirectsToTheProvider() async throws {
        // Arrange
        let provider = try #require(URL(string: "http://127.0.0.1:9/provider"))
        let options = SynapseOptions(
            passwordSignIn: .refused,
            identityProvider: OIDCProvider(
                issuer: provider, clientID: "fabric-client", clientSecret: "fabric-secret",
                discovery: .explicit(
                    authorization: provider.appending(path: "authorize"), token: provider.appending(path: "token"),
                    userInfo: provider.appending(path: "userinfo"), keys: provider.appending(path: "jwks"))),
            ssoClientWhitelist: ["http://127.0.0.1/"])

        try await SynapseInstance.withInstance(options, using: await Self.ownSlot()) { instance in
            // Act
            let login = try await instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/login"), as: nil)
            let redirect = try await Self.redirect(
                of: instance.baseURL.appending(path: "_matrix/client/v3/login/sso/redirect/oidc-google")
                    .appending(queryItems: [URLQueryItem(name: "redirectUrl", value: "http://127.0.0.1:4321/done")]))

            // Assert
            let flows = try login.document().root.member("flows").elements()
            let types = try flows.map { try $0.decode(String.self, at: "type") }
            #expect(types.contains("m.login.sso"))
            #expect(!types.contains("m.login.password"))
            let sso = try #require(flows.first { (try? $0.decode(String.self, at: "type")) == "m.login.sso" })
            let providers = try sso.member("identity_providers").elements()
            #expect(try providers.map { try $0.decode(String.self, at: "id") } == ["oidc-google"])
            #expect(try providers.map { try $0.decode(String.self, at: "brand") } == ["google"])
            let location = try #require(redirect.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
            let query = Dictionary((location.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
            #expect(location.path == "/provider/authorize")
            #expect(query["client_id"] == "fabric-client")
            #expect(query["redirect_uri"] == instance.oidcCallbackURL.absoluteString)
            #expect(query["scope"]?.split(separator: "+").sorted() == ["email", "openid", "profile"])
        }
    }

    /// Two tenants of the farm's shared Synapse are one server launched once: each registers its own users, which
    /// authenticate as themselves, and the operator command of tuwunel's admin room is refused on Synapse.
    @Test func farmSharesOneSynapseBetweenTenants() async throws {
        // Arrange
        let configuration = ServerConfiguration(serverName: "farm-synapse.test")
        let first = try await ServerFarm.shared.tenant(configuration, on: .synapse)
        let second = try await ServerFarm.shared.tenant(configuration, on: .synapse)

        // Act
        let alice = try await first.registerUser(prefix: "alice")
        let bob = try await second.registerUser(prefix: "bob")
        let whoami = try await second.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"), as: bob)
        let command = await #expect(throws: HarnessFailure.self) {
            try await first.operatorCommand(.forceLeaveRoom(user: alice.userID, room: try RoomId("!room:farm-synapse.test")))
        }

        // Assert
        #expect(await ServerFarm.shared.launches(of: configuration, on: .synapse) == 1)
        #expect(first.serverURL == second.serverURL)
        #expect(first.homeserver == .synapse)
        #expect(alice.userID.server.rawValue == "farm-synapse.test")
        #expect(try whoami.document().root.decode(String.self, at: "user_id") == bob.userID.rawValue)
        #expect(command == .invalidVariant(reason: "Synapse has no admin room; act as operatorAccount() through its admin API"))
    }

    /// The shared-secret MAC is the hex HMAC-SHA1 of the NUL-joined parts, as Synapse's admin API documents it; the
    /// value was computed with Python's `hmac.new(b"secret", b"n\x00u\x00p\x00notadmin", hashlib.sha1).hexdigest()`.
    @Test func sharedSecretMacMatchesPythonsHmac() {
        // Arrange
        let parts = ["n", "u", "p", "notadmin"]

        // Act
        let mac = SharedSecretRegistration.mac(secret: "secret", parts: parts)

        // Assert
        #expect(mac == Self.pythonMac)
    }

    /// `hmac.new(b"secret", b"n\x00u\x00p\x00notadmin", hashlib.sha1).hexdigest()`.
    private static let pythonMac = "0f2b4751fa14a68d6a6878c313b752580706c394"

    /// The `Location` of the answer to a GET of `url`, which must be a redirect; redirects are not followed.
    private static func redirect(of url: URL) async throws -> URL? {
        let session = URLSession(configuration: .ephemeral, delegate: RefusingRedirects(), delegateQueue: nil)
        let (_, response) = try await session.data(from: url)
        let http = try #require(response as? HTTPURLResponse)
        #expect((300..<400).contains(http.statusCode), "\(url) answered \(http.statusCode)")
        return (http.value(forHTTPHeaderField: "Location")).flatMap(URL.init(string:))
    }

    /// A pool slot of the test's own, so the test does not wait behind the shared pool's starts.
    private static func ownSlot() async -> PoolSlot {
        await HarnessPool(capacity: 1, environment: .current).acquire()
    }
}

/// A session delegate that hands a redirect back instead of following it.
private final class RefusingRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
