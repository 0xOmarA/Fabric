import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricNet
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricUI
import FabricTestScratchTesting
import Foundation
import FabricTestTime
import Testing

/// Settings › Accounts' "Sign in another device" in the composed app (ES 1.8.11, `login_token.yaml`, CR-W11-23): the
/// action follows the `m.get_login_token` capability the account's owner records, the API that issued the account's
/// tokens and the account's access, and `AccountLoginTokens` reads them again before it sends `POST /login/get_token`.
/// A test that asks for a token the account must not get dismisses the sheet before the window closes, so a request
/// sent anyway ends at once instead of waiting for a password nobody types.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LoginTokenCompositionTests {
    /// "Sign in another device" on a server whose `/capabilities` enables `m.get_login_token`: the account's owner records
    /// the capability, Settings offers the action, generating asks for the password in the window's authentication sheet,
    /// and the token the server issues is shown with its lifetime; the request carried the password the user entered.
    @Test func signInAnotherDeviceTokenIsOfferedAndIssuedThroughTheAuthenticationSheet() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, Self.capabilitiesPath, status: 200, body: Self.capabilities(getLoginToken: "{\"enabled\":true}"))
            scene.transport.answer(.post, Self.getToken, status: 401, body: SettingsCompositionTests.passwordChallenge)
        }
        open.window.openSettings(.account(try #require(open.window.session).surface.key, tab: .devices))
        let tokens = open.session.settings.loginTokens
        await open.scene.settle { tokens.state.availability != .unavailable(.notYetKnown) }
        let offered = tokens.offered

        // Act
        tokens.generate()
        await open.scene.settle { if case .authentication = open.window.form?.kind { true } else { tokens.state.activity != .authenticating } }
        let sheetKind = open.window.form?.kind
        let sheetIsTheSettingsStages =
            if case .authentication(let shown) = sheetKind { shown === open.session.settings.stages } else { false }
        open.scene.transport.answer(.post, Self.getToken, status: 200, body: #"{"login_token":"syt_settings_token","expires_in_ms":120000}"#)
        open.session.settings.stages.submitPassword("correct horse")
        await open.scene.settle { tokens.state.activity != .authenticating }
        let activity = tokens.state.activity
        let requests = open.scene.transport.count(.post, Self.getToken)
        await open.close()

        // Assert
        #expect(offered)
        #expect(sheetIsTheSettingsStages, "the settings' authentication sheet was not shown")
        #expect(activity == .showing(LoginTokenText("syt_settings_token"), remaining: .seconds(120)))
        #expect(requests == 2)
    }

    /// On a server whose `/capabilities` leaves `m.get_login_token` out, or lists it disabled, Settings does not offer
    /// "Sign in another device", and asking for a token anyway sends nothing.
    @Test(arguments: [nil, "{\"enabled\":false}"])
    func signInAnotherDeviceIsNotOfferedWithoutTheEnabledCapability(capability: String?) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, Self.capabilitiesPath, status: 200, body: Self.capabilities(getLoginToken: capability))
            scene.transport.answer(.post, Self.getToken, status: 401, body: SettingsCompositionTests.passwordChallenge)
        }
        open.window.openSettings(.account(try #require(open.window.session).surface.key, tab: .devices))
        let tokens = open.session.settings.loginTokens
        await open.scene.settle { tokens.state.availability != .unavailable(.notYetKnown) }

        // Act
        tokens.generate()
        let state = tokens.state
        let offered = tokens.offered
        let requests = open.scene.transport.count(.post, Self.getToken)
        tokens.dismiss()
        await open.close()

        // Assert
        #expect(state == LoginTokenState(availability: .unavailable(capability == nil ? .notAdvertised : .disabled), activity: .idle))
        #expect(!offered)
        #expect(requests == 0)
    }

    /// An account signed in through the OAuth 2.0 API is not offered "Sign in another device" even where the server's
    /// `/capabilities` enables `m.get_login_token`, since the endpoint's UIA belongs to the legacy API; asking anyway sends
    /// no `POST /login/get_token`.
    @Test func signInAnotherDeviceIsNotOfferedToAnAccountSignedInThroughOAuth() async throws {
        // Arrange
        let endpoint = try EndpointURL("https://auth.offline.invalid/oauth2/token")
        let session = OAuthSession(issuer: "https://auth.offline.invalid/", clientId: "client-1", tokenEndpoint: endpoint, revocationEndpoint: nil)
        let open = try await OpenWindow.launch(rooms: 1, api: .oauth(session)) { scene, _ in
            scene.transport.answer(.get, Self.capabilitiesPath, status: 200, body: Self.capabilities(getLoginToken: "{\"enabled\":true}"))
            scene.transport.answer(.post, Self.getToken, status: 401, body: SettingsCompositionTests.passwordChallenge)
        }
        open.window.openSettings(.account(try #require(open.window.session).surface.key, tab: .devices))
        let tokens = open.session.settings.loginTokens
        await open.scene.settle { tokens.state.availability != .unavailable(.notYetKnown) }

        // Act
        tokens.generate()
        let state = tokens.state
        let offered = tokens.offered
        let requests = open.scene.transport.count(.post, Self.getToken)
        tokens.dismiss()
        await open.close()

        // Assert
        #expect(state == LoginTokenState(availability: .unavailable(.signedInThroughOAuth), activity: .idle))
        #expect(!offered)
        #expect(requests == 0)
    }

    /// A guest account is not offered "Sign in another device" even where its stored server facts list
    /// `m.get_login_token` enabled (an earlier owner recorded them; a guest's own refresh never reads `/capabilities`,
    /// DC 9.10), since a guest's operations (`guest_access.md`) do not include the endpoint; asking anyway sends no
    /// `POST /login/get_token`.
    @Test func signInAnotherDeviceIsNotOfferedToAGuestAccount() async throws {
        // Arrange
        let facts = ServerFacts(
            versions: .unknown(.notYetLoaded), capabilities: .known(ServerCapabilities(getLoginToken: BooleanCapability(enabled: true))),
            mediaConfig: .unknown(.notYetLoaded), authMetadata: .unknown(.notYetLoaded), refreshedAt: try CommitSeq(1))
        let open = try await OpenWindow.launch(rooms: 1, access: .guest) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ServerFactsRecord.record(facts, in: &txn)
            }
            scene.transport.answer(.post, Self.getToken, status: 401, body: SettingsCompositionTests.passwordChallenge)
        }
        open.window.openSettings(.account(try #require(open.window.session).surface.key, tab: .devices))
        let tokens = open.session.settings.loginTokens
        await open.scene.settle { tokens.state.availability != .unavailable(.notYetKnown) }

        // Act
        tokens.generate()
        let state = tokens.state
        let offered = tokens.offered
        let requests = open.scene.transport.count(.post, Self.getToken)
        tokens.dismiss()
        await open.close()

        // Assert
        #expect(state == LoginTokenState(availability: .unavailable(.guestAccount), activity: .idle))
        #expect(!offered)
        #expect(requests == 0)
    }

    /// The account's tokens, last reported available, are asked for once the owner's periodic refresh (6 hours of
    /// awake time on the scene's clock) recorded `m.get_login_token` as disabled, which the test learns from the store's
    /// own change feed: `AccountLoginTokens.issue(responder:)` reads the stored facts again, answers
    /// `.unavailable(.disabled)` and sends no `POST /login/get_token`, so a stale "offered" never reaches the server. The
    /// wait for that record settles the scene, so the refresh's requests the wire holds fail as the scene rests.
    @Test func loginTokenRequestedAfterTheCapabilityWasDisabledSendsNothing() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 1, time: clock, syncJitter: .none) { scene, _ in
            scene.transport.answer(.get, Self.capabilitiesPath, status: 200, body: Self.capabilities(getLoginToken: "{\"enabled\":true}"))
            scene.transport.answer(.post, Self.getToken, status: 401, body: SettingsCompositionTests.passwordChallenge)
        }
        let surface = open.session.surface
        let flows = try #require(open.window.processParts?.reauthentication.flows)
        let issuer = AccountLoginTokens(
            account: surface.key, homeserver: surface.account.homeserver, user: surface.account.userId, readers: surface.readers,
            feed: surface.feed, flows: flows)
        open.window.openSettings(.account(try #require(open.window.session).surface.key, tab: .devices))
        let tokens = open.session.settings.loginTokens
        await open.scene.settle { tokens.state.availability != .unavailable(.notYetKnown) }
        let offered = tokens.offered
        let reported = await issuer.availability()
        open.scene.transport.answer(.get, Self.capabilitiesPath, status: 200, body: Self.capabilities(getLoginToken: "{\"enabled\":false}"))
        let recorded = surface.feed.subscribe([.serverFacts])
        await open.scene.waitForSleeper(ahead: ServerFactsSchedule.appPeriod)
        await clock.advance(by: ServerFactsSchedule.appPeriod)
        await open.scene.settle { !recorded.drain().isEmpty }

        // Act
        let issue = await issuer.issue(responder: CancellingSheet())
        let requests = open.scene.transport.count(.post, Self.getToken)
        await open.close()

        // Assert
        #expect(offered)
        #expect(reported == .available)
        #expect(issue == .unavailable(.disabled))
        #expect(requests == 0)
    }

    /// The path of `GET /capabilities`.
    static let capabilitiesPath = "/_matrix/client/v3/capabilities"
    /// The path of `POST /login/get_token`.
    static let getToken = "/_matrix/client/v1/login/get_token"

    /// A `/capabilities` body listing the room versions and, when given, `m.get_login_token` with the JSON `getLoginToken`.
    static func capabilities(getLoginToken: String?) -> String {
        let token = getLoginToken.map { #","m.get_login_token":"# + $0 } ?? ""
        return #"{"capabilities":{"m.room_versions":{"default":"11","available":{"11":"stable"}}"# + token + "}}"
    }
}

/// An authentication sheet the user cancels at once, so a request that should never have been sent ends instead of
/// waiting for an answer.
private struct CancellingSheet: UIAResponder {
    /// Cancels.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        .cancel
    }
}
