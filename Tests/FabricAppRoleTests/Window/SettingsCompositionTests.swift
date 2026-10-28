import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCallMedia
import FabricCore
import FabricE2EE
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTextLayout
import FabricUI
import FabricVoIP
import FabricWork
import Foundation
import Testing

/// The Settings window composed in the bundle (ES 1.8.11): every pane is a view over its subsystem's model, and the
/// models' backends act in the account's owner and on the homeserver: the sessions list and sign-out with its
/// interactive authentication sheet, the ledger's and the push rules' notification settings, the security pane's key
/// export, the media cache and the text size.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct SettingsCompositionTests {
    /// No pane of an account's Settings says that it is not available: every pane shows its form (the notification pane
    /// once the account's facts were read).
    @Test func everySettingsPaneShowsItsFormForTheShownAccount() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)

        // Act
        open.window.openSettings(.notifications)
        let panes = try #require(open.window.settings?.panes)
        let controllers = SettingsPane.allCases.map { panes.controller(for: $0) }
        let slot = try #require(controllers[SettingsPane.allCases.firstIndex(of: .notifications) ?? 0] as? PaneSlotController)
        await open.scene.settle { slot.form != nil }
        await open.close()

        // Assert
        #expect(controllers.allSatisfy { ($0 as? PaneSlotController)?.line.stringValue != AppCopy.paneNeedsAccount })
        #expect(controllers[SettingsPane.allCases.firstIndex(of: .appearance) ?? 0] is AppearancePaneController)
        #expect(controllers[SettingsPane.allCases.firstIndex(of: .media) ?? 0] is MediaPaneController)
        #expect(controllers[SettingsPane.allCases.firstIndex(of: .calls) ?? 0] is CallsPaneController)
        #expect(slot.form != nil)
    }

    /// Settings › Accounts lists the account's sessions as `GET /devices` answers, this device first.
    @Test func sessionsPaneListsTheServersDevicesThisDeviceFirst() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.transport.answer(.get, "/_matrix/client/v3/devices", status: 200, body: Self.devices(["OLDLAPTOP", "APPROLEDEV"]))

        // Act
        open.window.openSettings(.accounts)
        let sessions = open.session.settings.sessions
        await open.scene.settle { if case .listed = sessions.state.listing { true } else { false } }
        let listing = sessions.state.listing
        await open.close()

        // Assert
        guard case .listed(let listed) = listing else {
            Issue.record("the sessions were not listed: \(listing)")
            return
        }
        #expect(listed.map(\.id.rawValue) == ["APPROLEDEV", "OLDLAPTOP"])
        #expect(listed.first?.isCurrent == true)
    }

    /// On a homeserver that delegates to OAuth, the sessions pane gets the account-management links the discovery finds.
    @Test func sessionsPaneOfAnOAuthAccountGetsTheAccountManagementLinks() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let transport = open.scene.transport
        transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.11","v1.12"]}"#)
        transport.answer(.get, "/_matrix/client/v3/login", status: 200, body: #"{"flows":[{"type":"m.login.password"}]}"#)
        transport.answer(.get, "/_matrix/client/v1/auth_metadata", status: 200, body: Self.managedMetadata)

        // Act
        open.window.openSettings(.accounts)
        let settings = open.session.settings
        await open.scene.settle { settings.links != nil }
        let links = settings.links
        await open.close()

        // Assert
        #expect(links?.supports(.devicesList) == true)
    }

    /// "Sign in another device" on a server whose `/capabilities` enables `m.get_login_token`: the account's owner records
    /// the capability, Settings offers the action, generating asks for the password in the window's authentication sheet,
    /// and the token the server issues is shown with its lifetime; the request carried the password the user entered.
    @Test func signInAnotherDeviceTokenIsOfferedAndIssuedThroughTheAuthenticationSheet() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, "/_matrix/client/v3/capabilities", status: 200, body: Self.capabilities(getLoginToken: "{\"enabled\":true}"))
            scene.transport.answer(.post, Self.getToken, status: 401, body: Self.passwordChallenge)
        }
        open.window.openSettings(.accounts)
        let tokens = open.session.settings.loginTokens
        await open.scene.settle { tokens.offered }

        // Act
        tokens.generate()
        await open.scene.settle { if case .authentication = open.window.form?.kind { true } else { false } }
        let sheetKind = open.window.form?.kind
        open.scene.transport.answer(.post, Self.getToken, status: 200, body: #"{"login_token":"syt_settings_token","expires_in_ms":120000}"#)
        open.session.settings.stages.submitPassword("correct horse")
        await open.scene.settle { if case .showing = tokens.state.activity { true } else { false } }
        let activity = tokens.state.activity
        let requests = open.scene.transport.count(.post, Self.getToken)
        await open.close()

        // Assert
        guard case .authentication(let shown) = sheetKind else {
            Issue.record("the authentication sheet was not shown: \(String(describing: sheetKind))")
            return
        }
        #expect(shown === open.session.settings.stages)
        #expect(activity == .showing(LoginTokenText("syt_settings_token"), remaining: .seconds(120)))
        #expect(requests == 2)
    }

    /// On a server whose `/capabilities` leaves `m.get_login_token` out, or lists it disabled, Settings does not offer
    /// "Sign in another device", and asking for a token anyway sends nothing.
    @Test(arguments: [nil, "{\"enabled\":false}"])
    func signInAnotherDeviceIsNotOfferedWithoutTheEnabledCapability(capability: String?) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, "/_matrix/client/v3/capabilities", status: 200, body: Self.capabilities(getLoginToken: capability))
            scene.transport.answer(.post, Self.getToken, status: 401, body: Self.passwordChallenge)
        }
        open.window.openSettings(.accounts)
        let tokens = open.session.settings.loginTokens
        await open.scene.settle { tokens.state.availability != .unavailable(.notYetKnown) }

        // Act
        tokens.generate()
        let state = tokens.state
        let requests = open.scene.transport.count(.post, Self.getToken)
        await open.close()

        // Assert
        #expect(state == LoginTokenState(availability: .unavailable(capability == nil ? .notAdvertised : .disabled), activity: .idle))
        #expect(!tokens.offered)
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
            scene.transport.answer(.get, "/_matrix/client/v3/capabilities", status: 200, body: Self.capabilities(getLoginToken: "{\"enabled\":true}"))
            scene.transport.answer(.post, Self.getToken, status: 401, body: Self.passwordChallenge)
        }
        open.window.openSettings(.accounts)
        let tokens = open.session.settings.loginTokens
        await open.scene.settle { tokens.state.availability != .unavailable(.notYetKnown) }

        // Act
        tokens.generate()
        let state = tokens.state
        let requests = open.scene.transport.count(.post, Self.getToken)
        await open.close()

        // Assert
        #expect(state == LoginTokenState(availability: .unavailable(.signedInThroughOAuth), activity: .idle))
        #expect(!tokens.offered)
        #expect(requests == 0)
    }

    /// A guest account is not offered "Sign in another device" even where the server's `/capabilities` enables
    /// `m.get_login_token`, since a guest's operations (`guest_access.md`) do not include the endpoint; asking anyway sends
    /// no `POST /login/get_token`.
    @Test func signInAnotherDeviceIsNotOfferedToAGuestAccount() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: .guest) { scene, _ in
            scene.transport.answer(.get, "/_matrix/client/v3/capabilities", status: 200, body: Self.capabilities(getLoginToken: "{\"enabled\":true}"))
            scene.transport.answer(.post, Self.getToken, status: 401, body: Self.passwordChallenge)
        }
        open.window.openSettings(.accounts)
        let tokens = open.session.settings.loginTokens
        await open.scene.settle { tokens.state.availability != .unavailable(.notYetKnown) }

        // Act
        tokens.generate()
        let state = tokens.state
        let requests = open.scene.transport.count(.post, Self.getToken)
        await open.close()

        // Assert
        #expect(state == LoginTokenState(availability: .unavailable(.guestAccount), activity: .idle))
        #expect(!tokens.offered)
        #expect(requests == 0)
    }

    /// A push-rule setting of the notification pane (calls off) is recorded as a shared-document edit of the push rules.
    @Test func turningCallNotificationsOffRecordsThePushRuleEdit() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.openSettings(.notifications)
        let settings = open.session.settings
        await open.scene.settle { if case .ready = settings.notifications { true } else { false } }
        guard case .ready(let model) = settings.notifications else {
            Issue.record("the notification pane did not load")
            return
        }

        // Act
        model.apply(.rule(.calls(.off)))
        try await open.scene.waitForIntent("sync.sharedDocumentEdit", of: open.account.key, feed: open.session.surface.feed)
        let kinds = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(kinds.contains("sync.sharedDocumentEdit"))
    }

    /// Settings › Appearance changes the timeline's text size, as View › Bigger does.
    @Test func appearancePaneChangesTheTimelinesTextSize() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.openSettings(.appearance)
        let pane = try #require(open.window.settings?.panes.controller(for: .appearance) as? AppearancePaneController)
        _ = pane.view

        // Act
        pane.sizes.selectItem(at: TextSizeSteps.points.firstIndex(of: 18) ?? 0)
        pane.chooseSize(nil)
        let size = open.window.textLayout.style.textSize.points
        let stored = open.scene.preferences.textSize.points
        await open.close()

        // Assert
        #expect(size == 18)
        #expect(stored == 18)
    }

    /// Settings › Media's Clear Media Cache asks first and, confirmed, deletes the opened accounts' cached files.
    @Test func clearMediaCacheAsksAndDeletesTheCachedFiles() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let cacheFolder = open.scene.paths.account(open.account.key).mediaCache
        try FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
        try Data([1, 2, 3]).write(to: cacheFolder.appending(path: "leftover"))
        open.scene.prompts.confirmation = .confirmed
        open.window.openSettings(.media)
        let pane = try #require(open.window.settings?.panes.controller(for: .media) as? MediaPaneController)
        _ = pane.view

        // Act
        pane.clearCache(nil)
        await open.scene.settle { pane.cleared == 1 }
        let remains = FileManager.default.fileExists(atPath: cacheFolder.appending(path: "leftover").path(percentEncoded: false))
        await open.close()

        // Assert
        #expect(open.scene.prompts.confirmations == [AppCopy.clearMediaCacheQuestion])
        #expect(remains == false)
    }

    /// Settings › Media's automatic download limit is the limit the window's rows and galleries fetch under, and it is
    /// kept in the window's preferences.
    @Test func automaticDownloadLimitAppliesToTheWindowAndIsKept() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.openSettings(.media)
        let pane = try #require(open.window.settings?.panes.controller(for: .media) as? MediaPaneController)
        _ = pane.view

        // Act
        pane.limitPopUp.selectItem(at: MediaPaneController.limits.firstIndex(of: 5_242_880) ?? 0)
        pane.chooseLimit(nil)
        let applied = open.window.downloadLimit.bytes
        let kept = open.scene.preferences.automaticDownloadLimit
        await open.close()

        // Assert
        #expect(applied == 5_242_880)
        #expect(kept == 5_242_880)
    }

    /// Settings › Calls pins the camera the account's next call uses, and the privacy buttons open the camera's and the
    /// microphone's panes in System Settings.
    @Test func callsPanePinsTheNextCallsCameraAndOpensThePrivacyPanes() async throws {
        // Arrange
        let devices = CallDeviceChoice()
        let opener = RecordedSettingsPanes()
        let pane = CallsPaneController(
            devices: devices, cameras: [CameraDescription(uniqueID: "cam-1", name: "Desk Camera")], access: GrantedCapture(), systemSettings: opener)
        _ = pane.view

        // Act
        pane.cameraPopUp.selectItem(at: 1)
        pane.chooseCamera(nil)
        pane.openCameraSettings(nil)
        pane.openMicrophoneSettings(nil)

        // Assert
        #expect(devices.camera == .pinned(uniqueID: "cam-1"))
        #expect(opener.opened == [.cameraPrivacy, .microphonePrivacy])
        #expect(pane.cameraAccess.stringValue == AppCopy.access(.camera, .authorized))
    }

    /// Settings › Storage lists the damaged `ui.sqlite` copies kept in the data root.
    @Test func storagePaneListsTheDamagedInterfaceFiles() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let root = open.scene.paths.uiStore.deletingLastPathComponent()
        try Data("not a database".utf8).write(to: root.appending(path: "ui.sqlite.corrupt-1"))
        open.window.openSettings(.storage)
        let pane = try #require(open.window.settings?.panes.controller(for: .storage))
        _ = pane.view

        // Act
        let storage = try #require(open.window.settings?.panes.storageModel)
        await open.scene.settle { !storage.state.files.isEmpty }
        let names = storage.state.files.map(\.name)
        await open.close()

        // Assert
        #expect(names == ["ui.sqlite.corrupt-1"])
    }

    /// An old session of this Mac the server no longer lists (a retired account of the same user on this Mac) is offered in
    /// the window's sessions pane; signing it out there (the server answers 200 for a device it already removed, T9)
    /// answers the offer `removed` through the account's inbox, so its owner records `retiredSessionsOffered` done, and the
    /// list loaded after the sign-out no longer shows the old session.
    @Test func signingTheOldSessionOutInThePaneRecordsTheOfferDone() async throws {
        // Arrange
        let open = try await Self.launchWithAnOldSession()
        let transport = open.scene.transport
        transport.answer(.get, "/_matrix/client/v3/devices", status: 200, body: Self.devices(["APPROLEDEV"]))
        transport.answer(.post, "/_matrix/client/v3/delete_devices", status: 200, body: "{}")
        open.window.openSettings(.accounts)
        let sessions = open.session.settings.sessions
        await open.scene.settle { if case .listed = sessions.state.listing { true } else { false } }
        let offered = sessions.state.listing

        // Act
        sessions.requestSignOut(of: [try DeviceId("OLDLAPTOP")])
        sessions.confirmSignOut()
        await open.scene.settle { sessions.state.notice != nil && sessions.state.listing != .loading }
        let notice = sessions.state.notice
        let listing = sessions.state.listing
        let item = try await Self.offerState(settledFrom: .pending, in: open)
        await open.close()

        // Assert
        #expect(offered.oldSessions == ["OLDLAPTOP"])
        #expect(notice == .signedOut(count: 1))
        #expect(listing.oldSessions.isEmpty)
        #expect(listing.devices == ["APPROLEDEV"])
        #expect(item == .done)
    }

    /// Not Now in the window's sessions pane answers the offer `declined`: the owner records `retiredSessionsOffered`
    /// declined, nothing is signed out, and the pane stops showing the old session the server no longer lists.
    @Test func notNowInThePaneRecordsTheOfferDeclined() async throws {
        // Arrange
        let open = try await Self.launchWithAnOldSession()
        let transport = open.scene.transport
        transport.answer(.get, "/_matrix/client/v3/devices", status: 200, body: Self.devices(["APPROLEDEV"]))
        open.window.openSettings(.accounts)
        let sessions = open.session.settings.sessions
        await open.scene.settle { if case .listed = sessions.state.listing { true } else { false } }
        let offered = sessions.state.listing

        // Act
        sessions.declineOldSessions()
        await open.scene.settle { sessions.state.notice != nil }
        let notice = sessions.state.notice
        let listing = sessions.state.listing
        let item = try await Self.offerState(settledFrom: .pending, in: open)
        let deletes = transport.count(.post, "/_matrix/client/v3/delete_devices")
        await open.close()

        // Assert
        #expect(offered.oldSessions == ["OLDLAPTOP"])
        #expect(notice == .oldSessionsKept)
        #expect(listing.oldSessions.isEmpty)
        #expect(item == .declined)
        #expect(deletes == 0)
    }

    /// Launches the window over an account whose user has a retired account of device `OLDLAPTOP` on this Mac (its store
    /// gone), and waits until the owner's checklist offers it (`retiredSessionsOffered` pending).
    static func launchWithAnOldSession() async throws -> OpenWindow {
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            let registry = try await AccountRegistry.open(scene.paths, writer: .app, profile: .host, signals: LocalOnlySignals())
            let old = try AccountKey(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
            let row = try await registry.create(NewRegistration(key: old, userId: account.userId, deviceId: try DeviceId("OLDLAPTOP"), homeserver: account.homeserver))
            guard case .applied(let creating) = try await registry.transition(old, from: row.sequence, to: .creating(.creatingStore)),
                case .applied = try await registry.transition(old, from: creating.sequence, to: .active),
                case .retired = try await AccountRetirement(registry: registry).retire(old, reason: .deviceRevoked(.hardLogout))
            else {
                throw OldSessionSetupError.registry
            }
        }
        await open.waitUntilOwned()
        _ = try await offerState(settledFrom: nil, in: open)
        return open
    }

    /// The `retiredSessionsOffered` state of the shown account once it is recorded and differs from `previous`.
    static func offerState(settledFrom previous: BootstrapState?, in open: OpenWindow) async throws -> BootstrapState? {
        while !Task.isCancelled {
            let state = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
                try DeviceBootstrap.rows(in: snapshot).first { $0.item == .retiredSessionsOffered }?.state
            }
            if let state, state != previous {
                return state
            }
            await Task.yield()
        }
        return nil
    }

    /// A `GET /devices` answer listing `devices`.
    static func devices(_ devices: [String]) -> String {
        let listed = devices.enumerated().map { #"{"device_id":"\#($0.element)","display_name":"\#($0.element)","last_seen_ts":\#(1_700_000_000_000 + $0.offset)}"# }
        return #"{"devices":[\#(listed.joined(separator: ","))]}"#
    }

    /// OAuth metadata with an account-management page.
    static let managedMetadata = [
        #"{"issuer":"https://offline.invalid/","authorization_endpoint":"https://offline.invalid/oauth/authorize","#,
        #""token_endpoint":"https://offline.invalid/oauth/token","registration_endpoint":"https://offline.invalid/oauth/register","#,
        #""response_types_supported":["code"],"grant_types_supported":["authorization_code","refresh_token"],"#,
        #""response_modes_supported":["query","fragment"],"code_challenge_methods_supported":["S256"],"#,
        #""account_management_uri":"https://offline.invalid/manage","account_management_actions_supported":["org.matrix.devices_list"]}"#,
    ].joined()

    /// The server's interactive-authentication challenge for the password stage.
    static let passwordChallenge = #"{"flows":[{"stages":["m.login.password"]}],"params":{},"session":"uia-session"}"#
    /// The path of `POST /login/get_token`.
    static let getToken = "/_matrix/client/v1/login/get_token"

    /// A `/capabilities` body listing the room versions and, when given, `m.get_login_token` with the JSON `getLoginToken`.
    static func capabilities(getLoginToken: String?) -> String {
        let token = getLoginToken.map { #","m.get_login_token":"# + $0 } ?? ""
        return #"{"capabilities":{"m.room_versions":{"default":"11","available":{"11":"stable"}}"# + token + "}}"
    }
}

/// Capture permissions that are all granted.
private struct GrantedCapture: CaptureAccessProvider {
    /// Every device is connected.
    func presence(of device: CaptureDevice) -> DevicePresence {
        .present
    }

    /// Granted.
    func authorization(for device: CaptureDevice) -> CaptureAuthorization {
        .authorized
    }

    /// Granted without asking.
    func requestAccess(for device: CaptureDevice) async -> AccessAnswer {
        .granted
    }
}

/// Why the old-session scene could not be set up.
enum OldSessionSetupError: Error {
    /// A registry transition was refused.
    case registry
}

/// The sessions a listing shows.
extension SessionsListing {
    /// The device IDs, in order; none while it is not listed.
    var devices: [String] {
        guard case .listed(let sessions) = self else {
            return []
        }
        return sessions.map(\.id.rawValue)
    }

    /// The device IDs of the old sessions of this Mac it offers.
    var oldSessions: [String] {
        guard case .listed(let sessions) = self else {
            return []
        }
        return sessions.filter { if case .oldSessionOfThisMac = $0.origin { true } else { false } }.map(\.id.rawValue)
    }
}
