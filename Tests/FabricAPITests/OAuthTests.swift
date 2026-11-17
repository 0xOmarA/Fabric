import FabricAPI
import FabricCore
import FabricJSON
import Foundation
import Testing

/// The OAuth wire models, the one-shot authorisation attempt and the PKCE challenge.
struct OAuthTests {
    /// The S256 challenge of the RFC 7636 appendix B verifier is the RFC's challenge, and for verifiers of
    /// every legal length it equals Python's `hashlib` and `base64` (a counterpart that shares no code with
    /// the plain-Swift SHA-256).
    @Test func pkceChallengeMatchesRfcVectorAndPythonHashlib() throws {
        // Arrange
        let rfc = try #require(PKCEVerifier("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"))
        let verifiers = (43...128).map { length in String((0..<length).map { index in Array("ABCxyz019-._~")[(index * 7 + length) % 13] }) }
        let python = try SpecFixtures.runPython(Self.challenger, arguments: [], input: Data(JSONValue.array(verifiers.map { .string($0) }).encoded()))
        #expect(python.status == 0, "\(python.standardError)")
        let expected = try JSONDocument.parse(python.standardOutput).root.decode([String].self)

        // Act
        let challenges = try verifiers.map { text in try #require(PKCEVerifier(text)).challenge }

        // Assert
        #expect(rfc.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        #expect(challenges == expected)
        #expect(PKCEVerifier("too-short") == nil)
        #expect(PKCEVerifier(String(repeating: "a", count: 129)) == nil)
        #expect(PKCEVerifier(String(repeating: "a", count: 42) + "!") == nil)
    }

    /// An attempt asks the authorisation endpoint for the code grant with PKCE S256, the exact redirect URI
    /// of the registration, a 32-character `state`, and the Matrix scope with the device ID and no `openid`;
    /// sign-up adds `prompt=create` and is refused when the server does not offer it.
    @Test func authorizationAttemptBuildsTheCodeGrantUrl() throws {
        // Arrange
        var generator = SequenceGenerator(values: Array(0..<200).map { UInt64($0) &* 0x9E37_79B9_7F4A_7C15 })
        let metadata = try Self.metadata(prompts: ["create"])
        let deviceId = try DeviceId("ABCDEFGHIJ")
        let redirect = OAuthRedirect.oauthCallback(channel: .tests)

        // Act
        let attempt = try AuthorizationAttempt.begin(
            metadata: metadata, clientId: "client-1", redirectURI: redirect, deviceId: deviceId, intent: .signUp, using: &generator)
        let components = try #require(URLComponents(url: attempt.url, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let withoutPrompt = try Self.metadata(prompts: [])
        let refused = #expect(throws: AuthorizationAttemptError.self) {
            _ = try AuthorizationAttempt.begin(
                metadata: withoutPrompt, clientId: "c", redirectURI: redirect, deviceId: deviceId, intent: .signUp)
        }

        // Assert
        #expect(components.host == "account.example.org")
        #expect(components.path == "/oauth2/auth")
        #expect(items["response_type"] == "code")
        #expect(items["client_id"] == "client-1")
        #expect(items["redirect_uri"] == "\(Channel.tests.bundleIdentifier):/oauth/callback")
        #expect(items["scope"] == "urn:matrix:client:api:* urn:matrix:client:device:ABCDEFGHIJ")
        #expect(items["code_challenge_method"] == "S256")
        #expect(items["code_challenge"] == attempt.verifier.challenge)
        #expect(items["response_mode"] == "query")
        #expect(items["prompt"] == "create")
        #expect(items["state"] == attempt.state.text)
        #expect(attempt.state.text.count == 32)
        #expect(refused == .signUpNotOffered)
        #expect(!(items["scope"] ?? "").contains("openid"))
    }

    /// The Matrix scope tokens follow the versions the server advertises (audit test-strength-3, B21): from v1.15 on, the
    /// specification's `urn:matrix:client:` names; a server advertising only older versions gets MSC2967's
    /// `urn:matrix:org.matrix.msc2967.client:` names, which older authentication servers know; either way exactly one
    /// device token and no `openid`.
    @Test func theScopeNamesFollowTheVersionsTheServerAdvertises() throws {
        // Arrange
        let metadata = try Self.metadata(prompts: [])
        let deviceId = try DeviceId("ABCDEFGHIJ")
        let redirect = OAuthRedirect.oauthCallback(channel: .tests)
        let advertised: [[String]] = [["v1.14"], ["r0.6.1", "v1.11"], ["v1.15"], ["v1.14", "v1.16"]]

        // Act
        let names = advertised.map { MatrixScopeNames.asked(of: SupportedVersions(versions: $0)) }
        let scopes = try names.map { names in
            let attempt = try AuthorizationAttempt.begin(
                metadata: metadata, clientId: "c", redirectURI: redirect, deviceId: deviceId, intent: .signIn, scopeNames: names)
            let components = try #require(URLComponents(url: attempt.url, resolvingAgainstBaseURL: false))
            return components.queryItems?.first { $0.name == "scope" }?.value
        }

        // Assert
        #expect(names == [.msc2967, .msc2967, .stable, .stable])
        #expect(
            scopes == [
                "urn:matrix:org.matrix.msc2967.client:api:* urn:matrix:org.matrix.msc2967.client:device:ABCDEFGHIJ",
                "urn:matrix:org.matrix.msc2967.client:api:* urn:matrix:org.matrix.msc2967.client:device:ABCDEFGHIJ",
                "urn:matrix:client:api:* urn:matrix:client:device:ABCDEFGHIJ",
                "urn:matrix:client:api:* urn:matrix:client:device:ABCDEFGHIJ",
            ])
    }

    /// Every error an authorisation server redirects back with (RFC 6749 4.1.2.1) is read as its own code, so the sign-in
    /// page can say which kind it is; an unknown code is kept as it came.
    @Test func callbackErrorsAreReadAsTheirOwnCodes() throws {
        // Arrange
        var generator = SequenceGenerator(values: Array(0..<200).map { UInt64($0) &* 0x9E37_79B9_7F4A_7C15 })
        let attempt = try AuthorizationAttempt.begin(
            metadata: try Self.metadata(prompts: []), clientId: "c", redirectURI: OAuthRedirect.oauthCallback(channel: .tests),
            deviceId: try DeviceId("ABCDEFGHIJ"), intent: .signIn, using: &generator)
        let wire = ["access_denied", "server_error", "temporarily_unavailable", "invalid_scope", "unauthorized_client", "unsupported_response_type",
            "consent_required"]

        // Act
        let read = try wire.map { error in
            attempt.interpret(callback: try #require(URL(string: "\(Channel.tests.bundleIdentifier):/oauth/callback?error=\(error)&state=\(attempt.state.text)")))
        }

        // Assert
        #expect(
            read == [
                .denied(.accessDenied), .denied(.serverError), .denied(.temporarilyUnavailable), .denied(.invalidScope), .denied(.unauthorizedClient),
                .denied(.unsupportedResponseType), .denied(.unknown("consent_required")),
            ])
    }

    /// A redirect with the attempt's `state` and a code is the code; a different `state` is ignored; the
    /// server's denial is reported with its code; a redirect to another URI (the release identity's, on purpose),
    /// without a state, or without a code is not a callback at all.
    @Test func callbackParsingDistinguishesCodeDenialMismatchAndGarbage() throws {
        // Arrange
        var generator = SequenceGenerator(values: Array(0..<200).map { UInt64($0) &* 0x2545_F491_4F6C_DD1D })
        let scheme = Channel.tests.bundleIdentifier
        let redirect = OAuthRedirect.oauthCallback(channel: .tests)
        let attempt = try AuthorizationAttempt.begin(
            metadata: try Self.metadata(prompts: []), clientId: "c", redirectURI: redirect, deviceId: try DeviceId("ABCDEFGHIJ"),
            intent: .signIn, using: &generator)
        let state = attempt.state.text
        func url(_ text: String) throws -> URL { try #require(URL(string: text)) }

        // Act
        let code = attempt.interpret(callback: try url("\(scheme):/oauth/callback?code=abc123&state=\(state)"))
        let mismatch = attempt.interpret(callback: try url("\(scheme):/oauth/callback?code=abc123&state=other"))
        let denied = attempt.interpret(callback: try url("\(scheme):/oauth/callback?error=access_denied&state=\(state)"))
        let wrongRedirect = attempt.interpret(callback: try url("app.fabric.mac:/oauth/callback?code=abc123&state=\(state)"))
        let noState = attempt.interpret(callback: try url("\(scheme):/oauth/callback?code=abc123"))
        let noCode = attempt.interpret(callback: try url("\(scheme):/oauth/callback?state=\(state)"))

        // Assert
        #expect(code == .code(AuthorizationCode("abc123")))
        #expect(mismatch == .stateMismatch)
        #expect(denied == .denied(.accessDenied))
        #expect(wrongRedirect == .malformed)
        #expect(noState == .malformed)
        #expect(noCode == .malformed)
    }

    /// The code exchange consumes the attempt and carries the verifier, the redirect URI and the client in
    /// the form body the token endpoint expects.
    @Test func codeExchangeFormCarriesVerifierAndRedirect() throws {
        // Arrange
        var generator = SequenceGenerator(values: Array(0..<200).map { UInt64($0) &* 0xBF58_476D_1CE4_E5B9 })
        let scheme = Channel.tests.bundleIdentifier
        let attempt = try AuthorizationAttempt.begin(
            metadata: try Self.metadata(prompts: []), clientId: "client-1", redirectURI: "\(scheme):/oauth/callback",
            deviceId: try DeviceId("ABCDEFGHIJ"), intent: .signIn, using: &generator)
        let verifier = attempt.verifier

        // Act
        let request = attempt.tokenRequest(exchanging: AuthorizationCode("the-code"))
        let form = request.form.fields.map { "\($0.name)=\($0.value)" }

        // Assert
        #expect(
            form == [
                "grant_type=authorization_code", "code=the-code", "redirect_uri=\(scheme):/oauth/callback", "client_id=client-1",
                "code_verifier=\(verifier.revealForTokenRequest())",
            ])
        #expect(String(decoding: request.form.bytes, as: UTF8.self).hasPrefix("grant_type=authorization_code&code=the-code&redirect_uri=\(scheme)%3A%2Foauth%2Fcallback"))
    }

    /// The refresh, device and revocation requests are forms with the fields their RFCs name, and none of
    /// them prints a secret.
    @Test func refreshDeviceAndRevocationFormsCarryTheirFields() throws {
        // Arrange
        let refresh = OAuthTokenRequest(clientId: "c1", grant: .refreshToken(RefreshToken("rt-1")))
        let device = OAuthTokenRequest(clientId: "c1", grant: .deviceCode(DeviceCode("dc-1")))
        let revoke = OAuthRevocationRequest(clientId: "c1", token: .refresh(RefreshToken("rt-1")))
        let revokeAccess = OAuthRevocationRequest(clientId: "c1", token: .access(AccessToken("at-1")))

        // Act
        let forms = [refresh.form, device.form, revoke.form, revokeAccess.form].map { form in
            form.fields.map { "\($0.name)=\($0.value)" }
        }
        let printed = "\(refresh) \(device) \(revoke)"

        // Assert
        #expect(forms[0] == ["grant_type=refresh_token", "refresh_token=rt-1", "client_id=c1"])
        #expect(forms[1] == ["grant_type=urn:ietf:params:oauth:grant-type:device_code", "device_code=dc-1", "client_id=c1"])
        #expect(forms[2] == ["token=rt-1", "token_type_hint=refresh_token", "client_id=c1"])
        #expect(forms[3] == ["token=at-1", "token_type_hint=access_token", "client_id=c1"])
        #expect(!printed.contains("rt-1") && !printed.contains("dc-1"))
    }

    /// Fabric's registration metadata is what the design fixes: native client, Fabric's name and URI, the
    /// channel's bundle identifier as the one redirect scheme, the code, refresh and device grants, and no
    /// client authentication. The real channels' names are written out on purpose: they are what the owner's builds
    /// register with his server. Every channel's scheme starts with the reverse DNS of `client_uri`'s host, as the
    /// specification and tuwunel require (E13).
    @Test func clientMetadataIsConstantPerChannel() throws {
        // Arrange
        let release = OAuthClientMetadata.fabric(channel: .release)
        let development = OAuthClientMetadata.fabric(channel: .development)
        let tests = OAuthClientMetadata.fabric(channel: .tests)

        // Act
        let json = String(decoding: release.jsonValue().encoded(), as: UTF8.self)

        // Assert
        #expect(
            json
                == "{\"application_type\":\"native\",\"client_name\":\"Fabric\",\"client_uri\":\"https://mac.fabric.app\",\"redirect_uris\":[\"app.fabric.mac:/oauth/callback\"],\"response_types\":[\"code\"],\"grant_types\":[\"authorization_code\",\"refresh_token\",\"urn:ietf:params:oauth:grant-type:device_code\"],\"token_endpoint_auth_method\":\"none\"}")
        #expect(development.redirectURIs == ["app.fabric.mac.dev:/oauth/callback"])
        #expect(OAuthRedirect.ssoCallback(channel: .release) == "app.fabric.mac:/sso/callback")
        #expect(tests.redirectURIs == ["app.fabric.mac.tests:/oauth/callback"])
        #expect(Channel.allCases.allSatisfy { OAuthRedirect.oauthCallback(channel: $0).hasPrefix("app.fabric.mac") })
    }

    /// Token, registration and device answers decode; an error body names its OAuth code, with unknown
    /// codes kept; the metadata knows which grants and prompts the server offers and builds the
    /// account-management URL for a supported action.
    @Test func oauthAnswersDecodeAndMetadataKnowsItsOffers() throws {
        // Arrange
        let token = "{\"access_token\":\"at\",\"token_type\":\"Bearer\",\"expires_in\":300,\"refresh_token\":\"rt\",\"scope\":\"urn:matrix:client:api:*\"}"
        let device = "{\"device_code\":\"dc\",\"user_code\":\"WDJB-MJHT\",\"verification_uri\":\"https://account.example.org/device\",\"verification_uri_complete\":\"https://account.example.org/device?user_code=WDJB-MJHT\",\"expires_in\":600,\"interval\":7}"
        let errors = ["{\"error\":\"invalid_grant\",\"error_description\":\"Refresh token reused\"}", "{\"error\":\"slow_down\"}", "{\"error\":\"urn:example:odd\"}"]
        let metadata = try Self.metadata(prompts: ["create"], device: true)

        // Act
        let tokens = try OAuthTokenResponse(json: try JSONDocument.parse(Array(token.utf8)).root)
        let authorization = try DeviceAuthorizationResponse(json: try JSONDocument.parse(Array(device.utf8)).root)
        let codes = try errors.map { try OAuthErrorBody(json: try JSONDocument.parse(Array($0.utf8)).root).error }
        let url = metadata.accountManagementURL(for: .deviceView, deviceId: try DeviceId("ABCDEFGHIJ"))

        // Assert
        #expect(tokens.expiresIn == 300)
        #expect(tokens.tokenType == "Bearer")
        #expect(tokens.accessToken == AccessToken("at"))
        #expect(tokens.refreshToken == RefreshToken("rt"))
        #expect(authorization.interval == 7)
        #expect(authorization.userCode == "WDJB-MJHT")
        #expect(authorization.deviceCode == DeviceCode("dc"))
        #expect(codes == [.invalidGrant, .slowDown, .unknown("urn:example:odd")])
        #expect(metadata.supportsDeviceGrant)
        #expect(metadata.supportsRegistrationPrompt)
        #expect(url?.absoluteString == "https://account.example.org/manage?action=org.matrix.device_view&device_id=ABCDEFGHIJ")
        #expect(metadata.accountManagementURL(for: .crossSigningReset) == nil)
    }

    /// A refresh response that carries no expiry decodes with none, instead of inventing a lifetime.
    @Test func tokenResponseWithoutExpiryHasNoLifetime() throws {
        // Arrange
        let text = "{\"access_token\":\"at\",\"token_type\":\"Bearer\"}"

        // Act
        let response = try OAuthTokenResponse(json: try JSONDocument.parse(Array(text.utf8)).root)

        // Assert
        #expect(response.expiresIn == nil)
        #expect(response.refreshToken == nil)
    }

    /// Authorisation server metadata for the scenarios.
    private static func metadata(prompts: [String], device: Bool = false) throws -> AuthServerMetadata {
        AuthServerMetadata(
            issuer: "https://account.example.org/", authorizationEndpoint: try EndpointURL("https://account.example.org/oauth2/auth"),
            tokenEndpoint: try EndpointURL("https://account.example.org/oauth2/token"),
            deviceAuthorizationEndpoint: device ? try EndpointURL("https://account.example.org/oauth2/device") : nil,
            grantTypesSupported: ["authorization_code", "refresh_token"] + (device ? [OAuthGrantTypeName.deviceCode] : []),
            promptValuesSupported: prompts, accountManagementURI: "https://account.example.org/manage",
            accountManagementActionsSupported: [.deviceView, .profile])
    }

    /// Python's S256 challenge of each verifier of the JSON array on standard input.
    private static let challenger = """
        import base64, hashlib, json, sys

        def challenge(verifier):
            digest = hashlib.sha256(verifier.encode('ascii')).digest()
            return base64.urlsafe_b64encode(digest).rstrip(b'=').decode('ascii')

        json.dump([challenge(value) for value in json.loads(sys.stdin.read())], sys.stdout)
        """
}

/// A random number generator that replays fixed values, so attempts are reproducible in tests.
struct SequenceGenerator: RandomNumberGenerator {
    /// The values still to be handed out; the last one repeats when they run out.
    private var values: [UInt64]
    /// The next position.
    private var position = 0

    /// A generator over `values`.
    init(values: [UInt64]) {
        self.values = values
    }

    /// The next value.
    mutating func next() -> UInt64 {
        defer { position += 1 }
        return values[min(position, values.count - 1)]
    }
}
