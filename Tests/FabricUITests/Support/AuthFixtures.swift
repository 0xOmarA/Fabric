import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON

/// Values the authentication form tests build their scenarios from.
enum AuthFixtures {
    /// The homeserver of the scenarios.
    static let homeserver = try! HomeserverURL(validating: "https://example.org")

    /// The hosts a validation code may go to on `homeserver`, which declares no identity server and delegates to no
    /// authorisation server: `example.org` alone.
    static let hosts = ValidationHosts(homeserver: homeserver, identityServer: nil, issuer: nil)

    /// A local-network homeserver over plain `http`.
    static let localHomeserver = try! HomeserverURL(validating: "http://localhost:8008")

    /// Versions every fixture server speaks.
    static let versions = SupportedVersions(versions: ["v1.1", "v1.11"])

    /// A session of `user` on `device`.
    static func session(user: String = "@ada:example.org", device: String = "ABCDEFGHIJ") throws -> SignedInSession {
        SignedInSession(
            homeserver: homeserver, userId: try UserId(user), deviceId: try DeviceId(device), api: .legacy,
            tokens: IssuedTokens(access: AccessToken("token"), refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer)), signIn: .password)
    }

    /// Two well-formed terms policies, a privacy policy and terms of service, each in English and German.
    static func termsPolicies() throws -> [TermsPolicy] {
        [
            try TermsPolicy(
                id: "privacy_policy", version: "1.2",
                translations: [
                    try TermsTranslation(language: "en", name: "Privacy Policy", url: "https://example.org/privacy-en"),
                    try TermsTranslation(language: "de", name: "Datenschutz", url: "https://example.org/privacy-de"),
                ]),
            try TermsPolicy(
                id: "terms_of_service", version: "2.0",
                translations: [
                    try TermsTranslation(language: "en", name: "Terms of Service", url: "https://example.org/tos-en"),
                    try TermsTranslation(language: "de", name: "Nutzungsbedingungen", url: "https://example.org/tos-de"),
                ]),
        ]
    }

    /// A legacy profile offering the given flows.
    static func legacyProfile(_ flows: [LoginFlow], on server: HomeserverURL = homeserver) -> HomeserverProfile {
        HomeserverProfile(baseURL: server, identityServer: .none, versions: versions, auth: .legacy(LoginFlows(flows: flows)))
    }

    /// A profile whose homeserver delegates to an authorisation server, with the given legacy flows beside it.
    static func oauthProfile(createsAccounts: Bool, deviceGrant: Bool, legacy: [LoginFlow] = []) throws -> HomeserverProfile {
        let metadata = AuthServerMetadata(
            issuer: "https://auth.example.org/", authorizationEndpoint: try EndpointURL("https://auth.example.org/authorize"),
            tokenEndpoint: try EndpointURL("https://auth.example.org/token"),
            registrationEndpoint: try EndpointURL("https://auth.example.org/register"),
            deviceAuthorizationEndpoint: deviceGrant ? try EndpointURL("https://auth.example.org/device") : nil,
            promptValuesSupported: createsAccounts ? ["create"] : nil)
        let flows: LegacyFlowsAvailability = legacy.isEmpty ? .none : .flows(LoginFlows(flows: legacy))
        return HomeserverProfile(baseURL: homeserver, identityServer: .none, versions: versions, auth: .oauth(metadata, legacy: flows))
    }

    /// matrix.org's profile, decoded by the production decoders from the answers its servers sent (`MatrixOrgAnswers`):
    /// OAuth metadata, with legacy flows beside it whose `m.login.sso` sets `oauth_aware_preferred`.
    static func matrixOrgProfile() throws -> HomeserverProfile {
        let metadata = try AuthServerMetadata(json: try JSONDocument.parse(Array(MatrixOrgAnswers.authMetadata.utf8)).root)
        let flows = try LoginFlows(json: try JSONDocument.parse(Array(MatrixOrgAnswers.loginFlows.utf8)).root)
        let versions = try SupportedVersions(json: try JSONDocument.parse(Array(MatrixOrgAnswers.versions.utf8)).root)
        return HomeserverProfile(
            baseURL: try HomeserverURL(validating: "https://matrix-client.matrix.org"), identityServer: .none, versions: versions,
            auth: .oauth(metadata, legacy: .flows(flows)))
    }

    /// The `m.login.sso` flow of an OAuth 2.0 aware server, `oauth_aware_preferred` set (spec v1.18).
    static let ssoPreferringOAuth = LoginFlow(type: .sso, extensions: JSONObject(members: [JSONObject.Member(key: "oauth_aware_preferred", value: .bool(true))]))
}
