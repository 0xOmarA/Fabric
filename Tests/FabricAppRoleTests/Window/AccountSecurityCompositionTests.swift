import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Synchronization
import FabricTestTime
import Testing

/// Settings' account security through the composed window (R017, R030, R093, R018; DESIGN 3.24.1 to 3.24.3, 3.30.5;
/// CR-W14-25, CR-W14-27): the shown account's `AccountSettings` from the app's composition, its operations in the
/// account's owner and its requests on a scripted homeserver. On an OAuth server no device deletion, deactivation or
/// sign-out of every session is ever sent, and the account page's links follow what it lists; on a legacy server the
/// password change, the departures and their cancel run through the owner.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountSecurityCompositionTests {
    /// On an OAuth server whose page lists `org.matrix.device_delete`, the sessions pane lists the devices and renames
    /// natively (`PUT /devices/{id}`, read back with `GET /devices/{id}`), while signing another device out is the page's
    /// link with its ID: asked anyway, nothing is sent to a deletion endpoint.
    @Test func oauthAccountSessionsPaneRefersDeletionToTheAccountPage() async throws {
        // Arrange
        let open = try await Self.launch(.oauth(Self.metadata(actions: ["org.matrix.device_delete"])))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(.get, "/_matrix/client/v3/devices", status: 200, body: SettingsCompositionTests.devices(["APPROLEDEV", "OLDLAPTOP"]))
        transport.answer(.put, "/_matrix/client/v3/devices/OLDLAPTOP", status: 200, body: "{}")
        transport.answer(.get, "/_matrix/client/v3/devices/OLDLAPTOP", status: 200, body: #"{"device_id":"OLDLAPTOP","display_name":"Old Laptop"}"#)
        let sessions = open.session.settings.sessions
        await open.scene.settle { sessions.state.listing != .loading }
        let old = try DeviceId("OLDLAPTOP")

        // Act
        let route = sessions.signOutRoute(for: old)
        sessions.requestSignOut(of: [old])
        let refused = sessions.state.notice
        sessions.rename(old, to: "old laptop")
        await open.scene.settled { await sessions.settled() }
        let renamed = sessions.state.notice
        let listing = sessions.state.listing
        let deletions = transport.count(.post, "/_matrix/client/v3/delete_devices") + transport.paths(.delete, prefix: "/_matrix/client/v3/devices").count
        let reads = transport.count(.get, "/_matrix/client/v3/devices/OLDLAPTOP")
        await open.close()

        // Assert
        let link = DevicePageLink(action: .signOut, url: try #require(URL(string: "https://offline.invalid/manage?action=org.matrix.device_delete&device_id=OLDLAPTOP")))
        #expect(route == .accountPage(link))
        #expect(refused == .signOutNotOffered(.accountPage(link)))
        #expect(renamed == .renamed)
        #expect(listing.names == ["APPROLEDEV", "Old Laptop"])
        #expect(reads == 1)
        #expect(deletions == 0)
    }

    /// Asked directly, the sessions' device manager signs nothing out on an OAuth server without an account page: it
    /// answers that the server offers no sign-out, and no request reaches a deletion endpoint.
    @Test func deviceManagerSendsNoDeletionToAnOAuthServerWithoutAnAccountPage() async throws {
        // Arrange
        let open = try await Self.launch(.oauth(Self.metadata(actions: ["org.matrix.device_delete"], page: false)))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(.post, "/_matrix/client/v3/delete_devices", status: 200, body: "{}")
        let manager = try RestrictionSurfaceCompositionTests.deviceSessions(open)

        // Act
        let outcome = await manager.signOut([try DeviceId("OLDLAPTOP")], responder: LateSheet())
        let deletions = transport.count(.post, "/_matrix/client/v3/delete_devices") + transport.paths(.delete, prefix: "/_matrix/client/v3/devices").count
        await open.close()

        // Assert
        #expect(outcome == .notOffered(.unavailable(.noAccountManagementPage)))
        #expect(deletions == 0)
    }

    /// The production `AccountSettings` composes the departure and the password change: on a legacy v1.16 server all
    /// three actions are native and erasing is offered; a guest is offered none.
    @Test func accountSettingsComposesTheDeparture() async throws {
        // Arrange
        let member = try await Self.launch(.legacy(capabilities: "{}"))
        let guest = try await Self.launch(.legacy(capabilities: "{}"), access: .guest)

        // Act
        let security = member.session.settings.accountSecurity
        await security.refresh()
        let offered = security.actions
        let guestSecurity = guest.session.settings.accountSecurity
        await guestSecurity.refresh()
        let guestOffered = guestSecurity.actions
        await member.close()
        await guest.close()

        // Assert
        #expect([offered.password, offered.signOutEverywhere, offered.deactivation] == [.native, .native, .native])
        #expect(offered.erasure == .offered)
        #expect([guestOffered.password, guestOffered.signOutEverywhere, guestOffered.deactivation] == Array(repeating: .needsFullAccount, count: 3))
    }

    /// On an OAuth server that lists `org.matrix.account_deactivate`, Deactivate Account… opens that link and sends
    /// nothing; Sign Out of All Devices… is not offered and sends nothing either (CR-W14-25).
    @Test func oauthAccountDeactivationOpensTheAccountDeactivateLinkAndSendsNothing() async throws {
        // Arrange
        let open = try await Self.launch(.oauth(Self.metadata(actions: ["org.matrix.account_deactivate"])))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let settings = open.session.settings
        let opened = OpenedPages()
        settings.openPage = { opened.record($0) }
        let consent = DestructiveConsent(confirming: .account(open.session.surface.key))

        // Act
        let deactivation = await settings.accountSecurity.deactivate(erasure: .keepContent, consent: consent)
        let everywhere = await settings.accountSecurity.signOutEverywhere(consent: consent)
        let sent = transport.count(.post, "/_matrix/client/v3/account/deactivate") + transport.count(.post, "/_matrix/client/v3/logout/all")
        await open.close()

        // Assert
        let link = try #require(URL(string: "https://offline.invalid/manage?action=org.matrix.account_deactivate"))
        #expect(deactivation == .openedAccountPage(link))
        #expect(everywhere == .notOffered(.accountManagementPage))
        #expect(opened.pages == [link])
        #expect(sent == 0)
    }

    /// `m.change_password` disabled: the change is refused with the capability and no `POST /account/password` leaves.
    @Test func changePasswordDisabledByCapabilitySendsNothing() async throws {
        // Arrange
        let open = try await Self.launch(.legacy(capabilities: #"{"m.change_password":{"enabled":false}}"#))
        await open.waitUntilOwned()
        let transport = open.scene.transport

        // Act
        let outcome = await open.session.settings.accountSecurity.changePassword(current: "Old-Passw0rd", new: "N3w-Passw0rd!", otherSessions: .keep)
        let sent = transport.count(.post, "/_matrix/client/v3/account/password")
        await open.close()

        // Assert
        #expect(outcome == .notPermittedByServer(.capability(.changePassword)))
        #expect(sent == 0)
    }

    /// On an OAuth server the password is changed on the account page: Change Password opens its
    /// `org.matrix.profile` link through the window, answers that it did, and sends no `POST /account/password` even to
    /// a server that would accept one, nor writes an intent.
    @Test func oauthPasswordChangeOpensTheProfilePageAndSendsNothing() async throws {
        // Arrange
        let open = try await Self.launch(.oauth(Self.metadata(actions: ["org.matrix.profile"])))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(.post, "/_matrix/client/v3/account/password", status: 200, body: "{}")
        let settings = open.session.settings
        let opened = OpenedPages()
        settings.openPage = { opened.record($0) }

        // Act
        let outcome = await settings.accountSecurity.changePassword(current: "Old-Passw0rd", new: "N3w-Passw0rd!", otherSessions: .keep)
        let sent = transport.count(.post, "/_matrix/client/v3/account/password")
        let intents = await AccountDepartureCompositionTests.liveIntents(of: ChangePasswordOperation.kindID, in: open.session.surface.readers)
        await open.close()

        // Assert
        let link = try #require(URL(string: "https://offline.invalid/manage?action=org.matrix.profile"))
        #expect(outcome == .openedAccountPage(link))
        #expect(opened.pages == [link])
        #expect(sent == 0)
        #expect(intents == 0)
    }

    /// A new password that meets the specification's rule can still fail the server's own policy: its 400
    /// `M_WEAK_PASSWORD` reads as refused as weak by the server, not as another failure, after the one request.
    @Test func serverWeakPasswordRefusalReadsAsRefusedAsWeakByTheServer() async throws {
        // Arrange
        let open = try await Self.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(
            .post, "/_matrix/client/v3/account/password", status: 400, body: #"{"errcode":"M_WEAK_PASSWORD","error":"Password too weak"}"#)

        // Act
        let outcome = await open.session.settings.accountSecurity.changePassword(current: nil, new: "N3w-Passw0rd!", otherSessions: .keep)
        let sent = transport.count(.post, "/_matrix/client/v3/account/password")
        await open.close()

        // Assert
        #expect(outcome == .refusedAsWeakByServer)
        #expect(sent == 1)
    }

    /// A password change the server refuses with its own reason says that reason on the sheet, after "Fabric couldn't
    /// change your password." (C-426: it said only "The server refused the request."); the same refusal with no
    /// reason keeps the general sentence.
    @Test func aRefusedPasswordChangeSaysWhatTheServerSaid() async throws {
        // Arrange
        let open = try await Self.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        let path = "/_matrix/client/v3/account/password"
        transport.answerOnce(.post, path, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"Refused by the critique fixture"}"#)
        transport.answerOnce(.post, path, status: 403, body: #"{"errcode":"M_FORBIDDEN"}"#)

        // Act
        let said = await open.session.settings.accountSecurity.changePassword(current: nil, new: "N3w-Passw0rd!", otherSessions: .keep)
        let silent = await open.session.settings.accountSecurity.changePassword(current: nil, new: "N3w-Passw0rd!", otherSessions: .keep)
        let sent = transport.count(.post, path)
        await open.close()

        // Assert
        #expect(sent == 2)
        #expect(SettingsAccountModels.passwordSheet(after: said, server: "example.org")
            == .editing(newPassword: nil, other: "Fabric couldn't change your password. The server said: \u{201C}Refused by the critique fixture\u{201D}"), "\(said)")
        let plain = SettingsAccountModels.passwordSheet(after: silent, server: "example.org")
        #expect(plain != nil && plain != .editing(newPassword: nil, other: AccountFormCopy.passwordFailed), "\(silent)")
        #expect(!"\(String(describing: plain))".contains("The server said"))
    }

    /// A new password that misses the spec's parts is refused with what it misses before any intent is written or any
    /// request leaves, although the server would accept it.
    @Test func weakPasswordIsRefusedBeforeAnyRequest() async throws {
        // Arrange
        let open = try await Self.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(.post, "/_matrix/client/v3/account/password", status: 200, body: "{}")

        // Act
        let outcome = await open.session.settings.accountSecurity.changePassword(current: nil, new: "password", otherSessions: .keep)
        let sent = transport.count(.post, "/_matrix/client/v3/account/password")
        let intents = await AccountDepartureCompositionTests.liveIntents(of: ChangePasswordOperation.kindID, in: open.session.surface.readers)
        await open.close()

        // Assert
        guard case .tooWeak(let shortfall) = outcome else {
            Issue.record("the weak password was not refused: \(outcome)")
            return
        }
        #expect(shortfall.unmet == [.uppercaseLetter, .digit, .symbol])
        #expect(sent == 0)
        #expect(intents == 0)
    }

    /// The current password the form collected answers the server's password stage once, without asking the sheet:
    /// the second `POST /account/password` carries it with `logout_devices` false, and the change succeeds.
    @Test func currentPasswordAnswersThePasswordStageWithoutTheSheet() async throws {
        // Arrange
        let open = try await Self.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answerOnce(.post, "/_matrix/client/v3/account/password", status: 401, body: SettingsCompositionTests.passwordChallenge)
        transport.answer(.post, "/_matrix/client/v3/account/password", status: 200, body: "{}")
        let settings = open.session.settings

        // Act
        let outcome = await settings.accountSecurity.changePassword(current: "Old-Passw0rd", new: "N3w-Passw0rd!", otherSessions: .keep)
        let bodies = try transport.requests(.post, "/_matrix/client/v3/account/password").map { try JSONDocument.parse($0.body).root }
        let shown = settings.statistics.stagesShown
        await open.close()

        // Assert
        #expect(outcome == .changed)
        #expect(bodies.count == 2)
        #expect(try bodies.last?.member("auth").decode(String.self, at: "password") == "Old-Passw0rd")
        #expect(try bodies.last?.decode(Bool.self, at: "logout_devices") == false)
        #expect(try bodies.last?.decode(String.self, at: "new_password") == "N3w-Passw0rd!")
        #expect(shown == 0)
    }

    /// A departure queued behind another account operation (a sign-out waiting for its password) is cancelled while
    /// queued: its intent is removed first, the departure reads cancelled, and once the head is cancelled too nothing
    /// is left that could send `POST /logout/all` later.
    ///
    /// Both operations run as tracked tasks of the scene and the head's sheet parks at the sheet's wait, so each wait
    /// here ends when its condition holds or fails once the scene is at rest, whichever task the scheduler runs first.
    @Test func departureCancelledWhileQueuedNeverSendsLater() async throws {
        // Arrange
        let open = try await Self.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let scene = open.scene
        let transport = scene.transport
        transport.answer(.post, "/_matrix/client/v3/delete_devices", status: 401, body: SettingsCompositionTests.passwordChallenge)
        transport.answer(.post, "/_matrix/client/v3/logout/all", status: 200, body: "{}")
        let parts = try DepartureParts(open)
        let operations = parts.operations
        let head = ParkedSheet()
        let security = open.session.settings.accountSecurity
        let consent = DestructiveConsent(confirming: .account(parts.account))
        let old = try DeviceId("OLDLAPTOP")
        let headRun = scene.begin("test.deleteDevices") { await operations.run(DeleteDevicesOperation(devices: [old]), responder: head) }
        await scene.settle { head.wasAsked }
        let departure = scene.begin("test.signOutEverywhere") { await security.signOutEverywhere(consent: consent) }
        await scene.settle { departure.value != nil || ![.idle, .running(.notWritten)].contains(security.departure) }
        let progress = security.departure

        // Act
        let cancelled = await scene.settled { await security.cancelDeparture() }
        let outcome = await scene.result(of: departure)
        head.answer()
        let headEnd = await scene.result(of: headRun)
        let left = await AccountDepartureCompositionTests.liveIntents(of: LogoutAllOperation.kindID, in: open.session.surface.readers)
        let logouts = transport.count(.post, "/_matrix/client/v3/logout/all")
        await open.close()

        // Assert
        #expect(progress == .running(.queued))
        #expect(cancelled == .removed)
        #expect(outcome == .departed(.stayed(.ended(.cancelled))))
        #expect(headEnd == .ended(.cancelled))
        #expect(left == 0)
        #expect(logouts == 0)
    }

    /// A deactivation waiting at the password stage is cancelled through the departure: the parked intent is removed (so
    /// it no longer holds `.serial(.accountSecurity)`), the departure reads cancelled, and the one challenged request is
    /// the only `/account/deactivate` sent.
    @Test func cancelAtThePasswordStageRemovesTheParkedDeactivation() async throws {
        // Arrange
        let open = try await Self.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(.post, "/_matrix/client/v3/account/deactivate", status: 401, body: SettingsCompositionTests.passwordChallenge)
        let settings = open.session.settings
        let security = settings.accountSecurity
        let consent = DestructiveConsent(confirming: .account(open.session.surface.key))
        let departure = open.scene.begin("test.deactivate") { await security.deactivate(erasure: .keepContent, consent: consent) }
        await open.scene.settle { departure.value != nil || settings.stages.state != .idle }
        let asked = if case .asking = settings.stages.state { true } else { false }
        let progress = security.departure

        // Act
        let cancelled = await open.scene.settled { await security.cancelDeparture() }
        settings.stages.cancel()
        let outcome = await open.scene.result(of: departure)
        let left = await AccountDepartureCompositionTests.liveIntents(of: DeactivateAccountOperation.kindID, in: open.session.surface.readers)
        let sent = transport.count(.post, "/_matrix/client/v3/account/deactivate")
        await open.close()

        // Assert
        #expect(asked)
        #expect(progress == .running(.awaitingUser))
        #expect(cancelled == .removed)
        #expect(outcome == .departed(.stayed(.ended(.cancelled))))
        #expect(left == 0)
        #expect(sent == 1)
    }

    /// Erasing is withheld on a server before v1.10, which has no `erase`: nothing is sent. Keeping the content sends no
    /// `erase` at all, and the answer's `no-support` unbind result reaches the departure's outcome.
    @Test func deactivationSendsEraseOnlyFromV110AndCarriesTheUnbindResult() async throws {
        // Arrange
        let open = try await Self.launch(.legacy(capabilities: "{}", versions: #"["v1.9"]"#))
        await open.waitUntilOwned()
        let transport = open.scene.transport
        transport.answer(.post, "/_matrix/client/v3/account/deactivate", status: 200, body: #"{"id_server_unbind_result":"no-support"}"#)
        let security = open.session.settings.accountSecurity
        let consent = DestructiveConsent(confirming: .account(open.session.surface.key))

        // Act
        let erasing = await security.deactivate(erasure: .eraseContent, consent: consent)
        let erasingSent = transport.count(.post, "/_matrix/client/v3/account/deactivate")
        let keeping = await security.deactivate(erasure: .keepContent, consent: consent)
        let bodies = try transport.requests(.post, "/_matrix/client/v3/account/deactivate").map { try JSONDocument.parse($0.body).root }
        await open.close()

        // Assert
        #expect(erasing == .notOffered(.specVersion(MatrixVersion(major: 1, minor: 10))))
        #expect(erasingSent == 0)
        #expect(keeping == .departed(.journalEntered(.loggingOut(.stoppingOwners), .identityServerUnbind(.noSupport))))
        #expect(bodies.count == 1)
        #expect(bodies.first?["erase"] == nil)
    }

    /// Cancel Request on a departure's outcome whose answer comes after the person closed the sheet: the sheet stays
    /// closed. Before, the answer opened the closed sheet again, or replaced another departure's sheet opened meanwhile.
    @Test func aCancelRequestAnsweredAfterItsSheetClosedOpensNothing() async throws {
        // Arrange
        let open = try await Self.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let key = open.account.key
        open.window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(open.window.settings?.panes)
        _ = panes.content(for: .account(key, tab: .accountInformation))
        let models = try #require(panes.accountModels(key))
        let form = models.form
        let held = HeldFirstPass()
        models.departureCancelRead = { await held.pass() }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        form.showDepartureSheet(.outcome(.deactivate, ["The request stays."], cancelRequest: true))
        form.perform(.cancelDepartureRequest)
        await open.scene.settle { held.gate.waiting == 1 }
        form.perform(.closeDepartureSheet)
        let closed = form.departureSheet

        // Act
        held.gate.release()
        await open.scene.settle { held.firstLanded }
        _ = await open.scene.rest()
        let shown = form.departureSheet
        await open.close()

        // Assert
        #expect(closed == nil)
        #expect(shown == nil)
    }

    /// Two photos chosen one after the other while the first is still being decoded: the Photo sheet shows the second,
    /// the one the person chose last, and the first decode ending after it changes nothing. Before, the first picture's
    /// sheet replaced the second's.
    @Test func anEarlierPhotoDecodedLastNeverReplacesALaterChoicesSheet() async throws {
        // Arrange
        let first = try RoomPhotoCompositionTests.png()
        let second = first.deletingLastPathComponent().appending(path: "second.png", directoryHint: .notDirectory)
        try #require(RoomPhotoCompositionTests.pngBytes).write(to: second)
        let open = try await Self.launch(.legacy(capabilities: "{}"))
        await open.waitUntilOwned()
        let key = open.account.key
        open.window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(open.window.settings?.panes)
        _ = panes.content(for: .account(key, tab: .accountInformation))
        let models = try #require(panes.accountModels(key))
        let form = models.form
        let held = HeldFirstPass()
        models.photoDecoded = { await held.pass() }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        form.perform(.choosePhoto(first))
        await open.scene.settle { held.gate.waiting == 1 }
        form.perform(.choosePhoto(second))
        await open.scene.settle { form.photoSheet != nil }
        let later = form.photoSheet?.file

        // Act
        held.gate.release()
        await open.scene.settle { held.firstLanded }
        _ = await open.scene.rest()
        let shown = form.photoSheet?.file
        await open.close()

        // Assert
        #expect(later == second)
        #expect(shown == second)
    }

    /// A window over one account whose scripted homeserver answers its server facts as `facts` from before the window
    /// opens, so the owner's facts job and every policy read see the same answers. With `identityServer`, the store holds
    /// that `m.identity_server` content (a JSON object) as an earlier sync delivered it: the account's identity server
    /// choice.
    static func launch(_ facts: ScriptedFacts, access: TokenAccess = .member, identityServer: String? = nil) async throws -> OpenWindow {
        try await OpenWindow.launch(rooms: 1, access: access, prepare: prepared(facts, identityServer: identityServer))
    }

    /// `launch(_:identityServer:)` with the process on `time`, a manual source the test moves itself.
    static func launch(_ facts: ScriptedFacts, identityServer: String?, time: ManualTimeSource) async throws -> OpenWindow {
        try await OpenWindow.launch(rooms: 1, time: time, prepare: prepared(facts, identityServer: identityServer))
    }

    /// The scene's preparation for `launch`: the `m.identity_server` content `identityServer` when given, and the
    /// scripted answers to the server facts reads as `facts` says.
    private static func prepared(_ facts: ScriptedFacts, identityServer: String?) -> (AppScene, RegisteredAccount) async throws -> Void {
        { scene, account in
            if let identityServer {
                try await scene.syncGlobalAccountData(type: "m.identity_server", content: identityServer, in: account.key)
            }
            let transport = scene.transport
            switch facts {
            case .legacy(let capabilities, let versions):
                transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":\#(versions)}"#)
                transport.answer(.get, "/_matrix/client/v3/capabilities", status: 200, body: #"{"capabilities":\#(capabilities)}"#)
                transport.answer(.get, SettingsCompositionTests.authMetadataPath, status: 404, body: SettingsCompositionTests.noOAuth)
            case .oauth(let metadata):
                transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.16"]}"#)
                transport.answer(.get, "/_matrix/client/v3/capabilities", status: 200, body: #"{"capabilities":{}}"#)
                transport.answer(.get, SettingsCompositionTests.authMetadataPath, status: 200, body: metadata)
            }
        }
    }

    /// The scripted OAuth metadata of `https://offline.invalid` with its account page listing `actions`.
    nonisolated static func metadata(actions: [String]?, page: Bool = true) -> String {
        let listed = actions.map { #","account_management_actions_supported":["# + $0.map { "\"\($0)\"" }.joined(separator: ",") + "]" } ?? ""
        let uri = page ? #","account_management_uri":"https://offline.invalid/manage""# : ""
        return #"{"issuer":"https://offline.invalid/","authorization_endpoint":"https://offline.invalid/oauth/authorize","#
            + #""token_endpoint":"https://offline.invalid/oauth/token","response_types_supported":["code"]"# + uri + listed + "}"
    }
}

/// The server facts a scripted homeserver answers.
enum ScriptedFacts {
    /// A legacy server (no `/auth_metadata`) with this `capabilities` object and `versions` array.
    case legacy(capabilities: String, versions: String = #"["v1.16"]"#)
    /// An OAuth server with this `/auth_metadata` answer.
    case oauth(String)
}

/// The account pages the settings opened.
final class OpenedPages: Sendable {
    /// The pages, oldest first.
    private let state = Mutex<[URL]>([])

    /// The pages, oldest first.
    var pages: [URL] {
        state.withLock { $0 }
    }

    /// Records `url`.
    func record(_ url: URL) {
        state.withLock { $0.append(url) }
    }
}

/// The names a listing shows, the device ID for a device without a name.
extension SessionsListing {
    /// The names, in order.
    var names: [String] {
        guard case .listed(let sessions) = self else {
            return []
        }
        return sessions.map { $0.name?.revealForDisplay() ?? $0.id.rawValue }
    }
}

/// A sheet that waits for the user's answer, then gives the answer the test chose for the user (a cancel unless the test
/// says otherwise), parked meanwhile at the window's authentication-sheet wait (`stageWait`), which a scene counts as one
/// only the test ends: the operation asking it holds its lane while the scene rests, so a scene wait for what comes next
/// fails at rest instead of spinning on a task that never parks.
final class ParkedSheet: UIAResponder {
    /// The external wait the window's sheet parks its operation at (`UIAStageModel`); `AppScene` counts it as one only
    /// the test ends.
    static let stageWait = "ui.uiaStage"
    /// What the user answers: `.cancel`, or a password.
    private let reply: UIAAnswer
    /// When the user answers.
    private let moment: SheetAnswerMoment
    /// Where the sheet stands.
    private let turn = Mutex(SheetTurn.unasked)

    /// A sheet not yet asked that answers `reply` at `moment`.
    init(answering reply: UIAAnswer = .cancel, at moment: SheetAnswerMoment = .testAnswers) {
        self.reply = reply
        self.moment = moment
    }

    /// Whether the sheet was asked, read without awaiting, so a scene's wait reads it at rest.
    var wasAsked: Bool {
        turn.withLock { $0.asked }
    }

    /// The user answers the sheet with the sheet's reply: the operation waiting on it goes on, or the next ask ends at
    /// once.
    func answer() {
        let waiting = turn.withLock { $0.answered() }
        _ = waiting?.resume(returning: ())
    }

    /// Parks at `stageWait` until the user's answer (the test's, or the asking task's cancellation for a sheet answered
    /// as its run is cancelled), then answers the sheet's reply.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        await withTaskCancellationHandler {
            await ExternalWait.wait(on: Self.stageWait) { (resumer: TrackedResumer<Void, Never>) in
                if self.turn.withLock({ $0.asked(by: resumer) }) {
                    _ = resumer.resume(returning: ())
                }
            }
        } onCancel: {
            if case .runCancelled = self.moment {
                self.answer()
            }
        }
        return reply
    }
}

/// When the user answers a `ParkedSheet`.
enum SheetAnswerMoment {
    /// When the test calls `answer()`.
    case testAnswers
    /// The moment the operation asking it is cancelled, as a password the user typed just as this device was removed: an
    /// answer that arrives only after the cancellation, which the operation must not apply.
    case runCancelled
}

/// Where a `ParkedSheet` stands.
private enum SheetTurn {
    /// Never asked, never answered.
    case unasked
    /// Answered before anyone asked: the first ask ends at once.
    case answeredEarly
    /// Asked; the operation waits for the answer.
    case waiting(TrackedResumer<Void, Never>)
    /// Asked and answered.
    case answered

    /// Whether the sheet was asked.
    var asked: Bool {
        switch self {
        case .waiting, .answered: true
        case .unasked, .answeredEarly: false
        }
    }

    /// An ask parking at `resumer`; whether the answer came first, so the ask ends at once.
    mutating func asked(by resumer: TrackedResumer<Void, Never>) -> Bool {
        switch self {
        case .answeredEarly:
            self = .answered
            return true
        case .unasked, .waiting, .answered:
            self = .waiting(resumer)
            return false
        }
    }

    /// The answer; the waiting ask's resumer, none when nobody waits.
    mutating func answered() -> TrackedResumer<Void, Never>? {
        switch self {
        case .waiting(let resumer):
            self = .answered
            return resumer
        case .unasked:
            self = .answeredEarly
            return nil
        case .answeredEarly, .answered:
            return nil
        }
    }
}
