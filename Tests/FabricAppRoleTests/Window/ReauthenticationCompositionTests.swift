import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricStore
import FabricTestScratchTesting
import FabricUI
import Foundation
import Synchronization
import Testing

/// OAuth re-authentication of a soft-logged-out account through the composed app (ES 1.4.5, EI 1.11) over the
/// process's one shared `SignInFlows`: every re-authentication is its own authorisation flow, so it registers a new
/// client at its start (client-server API, "Client registration") and the account keeps the new `client_id` in its
/// stored `OAuthSession`.
///
/// Weaker oracle for the server: the wire answers discovery, registration, the token exchange, `whoami` and the own
/// `/keys/query` of the continuity check as a homeserver with an authorisation server would (the scene has no
/// network); OAuth against tuwunel is W4.3's integration suite.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ReauthenticationCompositionTests {
    /// Two OAuth re-authentications of the same account, each after a soft logout, each send a client registration,
    /// open the authorisation page with that registration's `client_id`, resume the session, and leave the second
    /// registration's `client_id` in the stored credentials.
    @Test func secondSoftLogoutReauthenticationRegistersANewClient() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        Self.scriptAuthorisationServer(on: open.scene.transport, account: open.account, keys: try await Self.identityKeys(of: open))

        // Act
        let first = try await Self.reauthenticate(open, registering: "client-1")
        let second = try await Self.reauthenticate(open, registering: "client-2")
        let registrations = open.scene.transport.count(.post, "/oauth/register")
        let presentedClients = open.scene.browser.requests.map { Self.query("client_id", of: $0.url) }
        await open.close()
        let stored = Mutex<CredentialsLookup?>(nil)
        try await open.scene.writeAsOwner(of: open.account.key, projections: false) { txn throws(StoreFailure) in
            let lookup = try CredentialsRecord.read(in: txn)
            stored.withLock { $0 = lookup }
        }

        // Assert
        #expect(first == .resumed)
        #expect(second == .resumed)
        #expect(registrations == 2)
        #expect(presentedClients == ["client-1", "client-2"])
        guard case .found(let row) = stored.withLock({ $0 }), case .oauth(let session) = row.api else {
            Issue.record("the stored credentials hold no OAuth session")
            return
        }
        #expect(session.clientId == "client-2")
        #expect(row.access == AccessToken("reauthenticated-token"))
    }

    /// Sign In Again opens its sign-in page (`SetupReauthenticationController`, headed by the homeserver's tile) in a sheet
    /// on the main window (DESIGN 3.22.10), not a window of its own: titled only to be a sheet, with no title bar buttons,
    /// not resizable, 520 pt wide and exactly as large as the page asks. A window of its own (`present(_:in:controller:)`)
    /// would be begun on no window, titled, closable and resizable. The sheet has no close button, so the page's Cancel,
    /// pressed while no attempt runs, ends it.
    @Test func signInAgainIsASignInPageInASheetOnTheMainWindow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        Self.scriptAuthorisationServer(on: open.scene.transport, account: open.account, keys: try await Self.identityKeys(of: open))
        let registry = try #require(open.composition.process?.registry)
        guard case .found(let row) = try await registry.account(open.account.key) else {
            throw ReauthenticationSceneError.noRegistryRow
        }
        _ = try await registry.transition(open.account.key, from: row.sequence, to: .softLoggedOut(.serverRequested))
        let server = SetupServer(name: open.account.homeserver.url.host() ?? "")

        // Act
        try #require(open.composition.bannerActions).perform(.reauthenticate)
        await open.commandsSettled()
        let form = try #require(open.window.form)
        let isReauthentication = if case .reauthentication = form.kind { true } else { false }
        let page = try #require(form.window.contentViewController as? SetupReauthenticationController)
        let shown = (
            form.sheetParent === open.window.window, form.window.styleMask, form.window.titlebarAppearsTransparent, form.window.frame.size,
            page.preferredContentSize, page.pageView.page.header, page.pageView.page.title
        )
        let cancel = try #require(page.pageView.leadingButton)
        let cancelTitle = cancel.title
        cancel.performClick(nil)
        let ended = open.window.form == nil
        await open.close()

        // Assert
        #expect(isReauthentication)
        #expect(shown.0)
        #expect(shown.1 == [.titled, .fullSizeContentView])
        #expect(shown.2)
        #expect(shown.3 == shown.4 && shown.4.width == SetupStageController.width, "window \(shown.3), page \(shown.4)")
        #expect(shown.5 == .serverTile(server))
        #expect(shown.6 == AuthCopy.reauthTitle)
        #expect(cancelTitle == SetupCopy.cancelButton)
        #expect(ended)
    }

    /// The identity keys of the Olm account the store of `open`'s account holds, which the own `/keys/query` of a
    /// continuity check must list.
    static func identityKeys(of open: OpenWindow) async throws -> DeviceIdentityKeys {
        let keys = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) -> DeviceIdentityKeys? in
            guard case .found(let account) = try OlmAccountStore.account(in: snapshot) else {
                return nil
            }
            return DeviceIdentityKeys(ed25519: account.identityKeys.ed25519, curve25519: account.identityKeys.curve25519)
        }
        return try #require(keys)
    }

    /// Waits until an earlier sheet closed, soft-logs the shown account out, opens Sign In Again, re-authenticates with OAuth while the authorisation
    /// server registers clients as `client`, answers the authorisation page with its own `state`, and returns where
    /// the sheet ends.
    static func reauthenticate(_ open: OpenWindow, registering client: String) async throws -> ReauthState {
        await open.scene.settle { open.window.form == nil }
        open.scene.transport.answer(.post, "/oauth/register", status: 201, body: #"{"client_id":"\#(client)"}"#)
        let registry = try #require(open.composition.process?.registry)
        guard case .found(let row) = try await registry.account(open.account.key) else {
            throw ReauthenticationSceneError.noRegistryRow
        }
        _ = try await registry.transition(open.account.key, from: row.sequence, to: .softLoggedOut(.serverRequested))
        let presented = open.scene.browser.requests.count
        try #require(open.composition.bannerActions).perform(.reauthenticate)
        await open.commandsSettled()
        guard case .reauthentication(let model) = open.window.form?.kind else {
            throw ReauthenticationSceneError.noSheet(open.scene.prompts.informations)
        }
        model.reauthenticateWithOAuth()
        await open.scene.settle { open.scene.browser.requests.count > presented || !Self.runs(model.state) }
        let request = try #require(open.scene.browser.requests.last, "\(model.state)")
        let state = try #require(Self.query("state", of: request.url))
        let callback = try #require(URL(string: "\(BuildIdentity.channel.bundleIdentifier):/oauth/callback?state=\(state)&code=code-\(client)"))
        open.scene.browser.end(.callback(callback))
        await open.scene.settle { !Self.runs(model.state) }
        return model.state
    }

    /// Whether an attempt still runs in `state`: signing in, or checking that the session is still this Mac's device.
    static func runs(_ state: ReauthState) -> Bool {
        switch state {
        case .working, .checking: true
        case .choosing, .resumed, .deviceReplaced, .notNeeded: false
        }
    }

    /// Answers discovery with an authorisation server beside the legacy API, its token exchange with a token for the
    /// account's own device, and the own `/keys/query` with the store's device keys, so the continuity check passes.
    static func scriptAuthorisationServer(on transport: CountingTransport, account: RegisteredAccount, keys: DeviceIdentityKeys) {
        let unrecognized = #"{"errcode":"M_UNRECOGNIZED","error":"Unrecognized request"}"#
        let user = account.userId.rawValue
        let device = account.deviceId.rawValue
        transport.answer(.get, "/.well-known/matrix/client", status: 404, body: unrecognized)
        transport.answer(.get, "/_matrix/client/versions", status: 200, body: SignInCompositionTests.oauthVersions)
        transport.answer(.get, "/_matrix/client/v1/auth_metadata", status: 200, body: SignInCompositionTests.oauthMetadata)
        transport.answer(.get, "/_matrix/client/v3/login", status: 200, body: #"{"flows":[{"type":"m.login.password"}]}"#)
        transport.answer(.post, "/oauth/token", status: 200, body: #"{"access_token":"reauthenticated-token","token_type":"Bearer"}"#)
        transport.answer(.get, "/_matrix/client/v3/account/whoami", status: 200, body: #"{"user_id":"\#(user)","device_id":"\#(device)"}"#)
        answerOwnKeysQuery(on: transport, account: account, keys: keys)
    }

    /// Answers the own `/keys/query` with the store's device keys, so a continuity check passes.
    static func answerOwnKeysQuery(on transport: CountingTransport, account: RegisteredAccount, keys: DeviceIdentityKeys) {
        let user = account.userId.rawValue
        let device = account.deviceId.rawValue
        transport.answer(
            .post, "/_matrix/client/v3/keys/query", status: 200,
            body: [
                #"{"device_keys":{"\#(user)":{"\#(device)":{"user_id":"\#(user)","device_id":"\#(device)","#,
                #""algorithms":["m.olm.v1.curve25519-aes-sha2","m.megolm.v1.aes-sha2"],"#,
                #""keys":{"ed25519:\#(device)":"\#(keys.ed25519)","curve25519:\#(device)":"\#(keys.curve25519)"},"#,
                #""signatures":{}}}}}"#,
            ].joined())
    }

    /// The query value `name` of `url`.
    private static func query(_ name: String, of url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }
}

/// Why the scene could not drive a re-authentication.
private enum ReauthenticationSceneError: Error {
    /// The account has no registry row.
    case noRegistryRow
    /// The sheet did not open; the window told the user these messages instead.
    case noSheet([String])
}
