import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricNet
import FabricTestHarness
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Identity provider pictures through the production executor (owner decision 16, answer 1; DESIGN 3.22.5;
/// `sso_login_flow.yaml`): tuwunel serves the unauthenticated legacy media reads (`allow_legacy_media`), alice uploads
/// a PNG, and the proxy adds an `m.login.sso` flow to `GET /login` whose providers name that upload as their `icon`, one
/// with a `brand` and no icon. The sign-in sheet fetches the picture without an access token through the thumbnail the
/// schema names for IdP icons; a provider without an icon gets no fetch and no picture, and under the `spec-minimum`
/// profile with the thumbnail answering 404 the button keeps the name alone.
///
/// Every wait is on the sheet's settling (its picture fetches are work it settles on) and the proxy's finished log; the
/// fetches' 5 s run on a manual clock that never moves.
@Suite(.reservedServerSlots(1))
@MainActor
struct ProviderPictureIntegrationTests {
    /// The variant whose tuwunel answers the legacy media reads.
    private static func variant(_ suite: String) -> InstanceVariant {
        InstanceVariant(suite: suite, media: .legacyReadsAllowed)
    }

    /// Uploads the PNG as alice, straight to tuwunel, and returns its content URI.
    private static func uploadIcon(_ env: LoginEnvironment) async throws -> String {
        let response = try await HarnessHTTP(baseURL: env.instance.baseURL).send(
            RawAdminRequest(method: .post, path: "/_matrix/media/v3/upload", upload: .init(data: generatedPNG(width: 64, height: 64), contentType: "image/png")),
            bearer: env.alice.accessToken
        ).requiring(status: 200..<300, path: "upload")
        return try response.document().root.decode(String.self, at: "content_uri")
    }

    /// Makes the proxy add an `m.login.sso` flow to `GET /login` with a provider whose icon is `icon` and one with a
    /// brand and no icon.
    private static func offerProviders(icon: String, on proxy: FaultProxy) async throws {
        let flow: JSONValue = [
            "type": "m.login.sso",
            "identity_providers": [
                ["id": "forge", "name": "Forge", "icon": .string(icon)],
                ["id": "github", "name": "GitHub", "brand": "github"],
            ],
        ]
        try await proxy.addRule(.exactPath("/_matrix/client/v3/login", method: .get), .rewrite([.append(path: "flows", values: [flow])]))
    }

    /// A sheet that looked up the proxy and settled: its probes answered and its picture fetches ended.
    private static func openSettled(_ env: LoginEnvironment) async throws -> SignInOptions {
        let model = SignInModel(backend: env.flows, accounts: NoSession(), deviceName: nil, time: ManualTimeSource().timeSource)
        model.submitServer(env.homeserver.baseText)
        _ = await untilState(of: model) { if case .discovering = $0 { false } else { true } }
        await model.settled()
        guard case .choosing(let options, _) = model.state else {
            throw PictureTestFailure.noMethodsPage
        }
        return options
    }

    /// The icon served through the proxy is fetched without a token from the unauthenticated thumbnail and leads its
    /// provider's button; the provider with a brand and no icon is not fetched and shows its name alone.
    @Test func iconServedThroughTheProxyIsFetchedWithoutATokenAndBrandDrawsNothing() async throws {
        try await LoginEnvironment.with(variant: Self.variant("n07-picture")) { @MainActor env in
            // Arrange
            let icon = try await Self.uploadIcon(env)
            let mxc = try MxcUri(icon)
            try await Self.offerProviders(icon: icon, on: env.proxy)
            let mark = try await env.proxy.logMark()

            // Act
            let page = try await Self.openSettled(env)
            let fetches = try await env.proxy.finishedLog(since: mark) { $0.path.contains("/thumbnail/") }

            // Assert
            let forge = SingleSignOnChoice.provider(id: "forge", name: UserText("Forge"))
            let github = SingleSignOnChoice.provider(id: "github", name: UserText("GitHub"))
            #expect(page.picture(of: forge).image != nil)
            #expect(page.picture(of: github) == .nameAlone)
            #expect(fetches.map(\.path) == ["/_matrix/media/v3/thumbnail/\(mxc.server.rawValue)/\(mxc.mediaId)"])
            #expect(fetches.map(\.status) == [200])
            #expect(fetches.allSatisfy { $0.accessToken == nil && $0.method == "GET" })
            #expect(fetches.first?.query["width"] == "32")
            #expect(env.sent.authorizations(pathPrefix: "/_matrix/media/") == [.none])
        }
    }

    /// Under the `spec-minimum` profile, with the thumbnail answering 404, the button shows the name alone.
    @Test func thumbnailAnswering404UnderSpecMinimumLeavesTheNameAlone() async throws {
        try await LoginEnvironment.with(variant: Self.variant("n07-picture-404")) { @MainActor env in
            // Arrange
            let icon = try await Self.uploadIcon(env)
            try await Self.offerProviders(icon: icon, on: env.proxy)
            try await env.proxy.setProfiles([.specMinimum])
            try await env.proxy.addRule(
                ProxyMatch(method: .get, path: "^/_matrix/media/v3/thumbnail/"),
                .replace(ReplacementResponse(status: 404, body: .json(["errcode": "M_NOT_FOUND", "error": "Not found"])), forward: .never))
            let mark = try await env.proxy.logMark()

            // Act
            let page = try await Self.openSettled(env)
            let fetches = try await env.proxy.finishedLog(since: mark) { $0.path.contains("/thumbnail/") }

            // Assert
            #expect(page.picture(of: .provider(id: "forge", name: UserText("Forge"))) == .nameAlone)
            #expect(page.singleSignOn.count == 2)
            #expect(page.picturesToFetch.isEmpty)
            #expect(fetches.map(\.status) == [404])
        }
    }
}

/// Why a picture test could not reach its starting state.
private enum PictureTestFailure: Error {
    /// The sheet did not end on the methods page.
    case noMethodsPage
}

/// An account completion the scenarios never reach: no session is issued.
private struct NoSession: AccountCompleting {
    /// Records the unexpected session and refuses it.
    func complete(_ grant: AccountGrant) async throws(AccountCreationFailure) -> AccountKey {
        Issue.record("a session was issued: \(grant)")
        throw .identifiers
    }
}
