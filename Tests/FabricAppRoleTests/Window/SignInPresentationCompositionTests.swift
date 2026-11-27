import AppKit
import FabricAccount
import FabricAPI
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Testing
@testable import FabricAppRole

/// The offscreen sign-in hosts retain their initiating windows and accounts.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SignInPresentationCompositionTests {
    /// Both Add Account entry points keep the attached conversation and dismiss through the visible Cancel.
    @Test(arguments: [false, true])
    func addAccountKeepsTheConversationAndReturnsOnCancel(fromSettings: Bool) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 4)
        let window = open.window
        let room = try #require(open.rooms.first)
        try await open.showHeader(of: room)
        let account = open.session
        let position = window.readingPlaces()
        if fromSettings {
            window.openSettings(.notifications)
            await open.scene.settle { window.settings != nil }
        }
        let parent = try #require(fromSettings ? window.settings?.window : window.window)
        let parts = try #require(window.processParts)

        // Act
        if fromSettings {
            parts.addAccountFromSettings()
        } else {
            window.addAccountFromMenu(nil)
        }
        let form = try #require(window.form)
        let surface = try #require(open.composition.signIn)
        let page = try #require(surface.controller.form as? SetupFlowController)
        let dismiss = page.pageView.page.footer.leading
        let hostWhileOpen = window.session
        let positionWhileOpen = window.readingPlaces()
        let settingsPane = window.settings?.model.pane
        if fromSettings {
            page.cancelOperation(nil)
        } else {
            page.pageView.leadingButton?.performClick(nil)
        }
        let hostAfterClose = window.session
        let positionAfterClose = window.readingPlaces()
        let closed = window.form == nil && open.composition.signIn == nil
        let currentRoom = hostAfterClose?.shownRoom
        let paneAfterClose = window.settings?.model.pane
        await open.close()

        // Assert
        #expect(form.sheetParent === parent && form.account == account.surface.key)
        #expect(dismiss?.title == "Cancel" && dismiss?.action == .cancel && dismiss?.isEnabled == true)
        #expect(hostWhileOpen === account && hostAfterClose === account && currentRoom == room)
        #expect(positionWhileOpen == position && positionAfterClose == position)
        #expect(closed && paneAfterClose == settingsPane)
    }

    /// The rail's account tile opens its menu as Slack's menu card (A67), and Add Account… pressed in it as an assistive
    /// client presses a row opens the sign-in page over the window, as the system's menu did.
    @Test func addAccountChosenInTheAccountTilesCardOpensTheSignInPage() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 4)
        let window = open.window
        let host = try #require(window.window)

        // Act
        window.shell.rail.accountTile.performClick(nil)
        let card = try #require(MenuCard.showing(in: host))
        let rows = (card.view.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
        let add = try #require(rows.first { $0.accessibilityLabel() == L10n.accountMenuAddAccount() })
        let pressed = add.accessibilityPerformPress()
        await open.scene.settle { window.form != nil }
        let form = window.form
        let cardGone = MenuCard.showing(in: host) == nil
        await open.close()

        // Assert
        #expect(pressed && cardGone)
        #expect(form != nil, "Add Account… in the card opened no sign-in page")
    }

    /// A prepared answer from a previous account presentation never replaces the current sheet, even after switching back.
    @Test(arguments: [false, true])
    func onlyTheCurrentAccountPresentationShowsItsPassword(returnToFirst: Bool) async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        let gate = HeldGate()
        let profile = HomeserverProfile(
            baseURL: try HomeserverURL(validating: "https://example.org"), identityServer: .none,
            versions: SupportedVersions(versions: ["v1.11"]), auth: .legacy(LoginFlows(flows: [LoginFlow(type: .password)])))
        let stale = ReauthenticationModel(backend: NoCredentialSubmission(), options: SignInOptions(profile))
        let latest = ReauthenticationModel(backend: NoCredentialSubmission(), options: SignInOptions(profile))
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        window.reauthenticationPreparation = { _, _ in
            await gate.pass()
            return .ready(stale)
        }
        window.presentReauthentication()
        await open.scene.settle { gate.waiting == 1 }
        try await WindowAccountSwitchTests.choose(AppScene.secondAccount, in: open)
        if returnToFirst {
            try await WindowAccountSwitchTests.choose(open.account.key, in: open)
        }
        let active = open.session.surface.account

        // Act
        window.reauthenticationPreparation = { _, _ in .ready(latest) }
        window.presentReauthentication()
        await open.scene.settle { window.form?.account == active.key }
        let current = try #require(window.form?.window.contentViewController as? SetupReauthenticationController)
        gate.release()
        await open.commandsSettled()
        let shown = window.form
        let sheets = window.statistics.reauthenticationSheets
        let browserRequests = open.scene.browser.requests.count
        await open.close()

        // Assert
        guard case .reauthentication(let model)? = shown?.kind else {
            Issue.record("the current credential sheet was lost")
            return
        }
        #expect(model === latest && shown?.account == active.key && sheets == 1)
        #expect(current.pageView.page.body?.words.contains(active.userId.rawValue) == true)
        #expect(current.pageView.page.fields.contains { $0.id == .password } && browserRequests == 0)
    }

    /// The replacement explanation survives the attempt and is still delivered if account retirement ends the sheet.
    @Test func aReplacedDeviceIsExplainedBeforeRetiringItsSheet() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let window = open.window
        let registry = try #require(open.composition.process?.registry)
        let row = open.session.surface.account
        let profile = HomeserverProfile(
            baseURL: row.homeserver, identityServer: .none,
            versions: SupportedVersions(versions: ["v1.11"]), auth: .legacy(LoginFlows(flows: [LoginFlow(type: .password)])))
        let model = ReauthenticationModel(backend: ReplacedCredentialSubmission(), options: SignInOptions(profile))
        window.reauthenticationPreparation = { _, _ in .ready(model) }
        window.presentReauthentication()
        await open.scene.settle { window.form != nil }
        let page = try #require(window.form?.window.contentViewController as? SetupReauthenticationController)
        let passwordField = try #require(page.pageView.field(.password))
        passwordField.stringValue = "fixture"

        // Act
        page.pageView.onEdit(.password, "fixture")
        page.perform(.signInWithPassword)
        await open.scene.settle { model.state == .deviceReplaced }
        await open.commandsSettled()
        let terminal = window.form?.window.contentViewController as? SetupReauthenticationController
        terminal?.view.layoutSubtreeIfNeeded()
        let reason = terminal?.pageView.page.notice
        let done = terminal?.pageView.page.footer.trailing?.action
        let passwordCleared = passwordField.stringValue.isEmpty
        let current = try #require(try await registry.accounts().first { $0.key == row.key })
        let retired = try await registry.transition(row.key, from: current.sequence, to: .retired(.deviceRevoked(.keysMissingAfterReauth)))
        await open.scene.settle { window.form == nil }
        let notices = open.scene.prompts.informations
        await open.close()

        // Assert
        let message = AuthCopy.reauthReplaced(for: row.userId.rawValue)
        #expect(reason == .weather(message, []))
        #expect(done == .finish && passwordCleared)
        #expect(notices.filter { $0 == message }.count == 1)
        if case .applied = retired {} else { Issue.record("retirement did not apply: \(retired)") }
    }
}

/// A credential sheet fixture with no route to a system session or live request.
private struct NoCredentialSubmission: ReauthenticationBackend {
    /// The gallery never submits a credential.
    func reauthenticate(with method: ReauthMethod, observer: any SignInFinishObserver) async throws(ReauthFailure) -> ReauthOutcome {
        throw .signIn(.cancelled)
    }
}

/// A credential result that simulates a server which can no longer identify the stored device.
private struct ReplacedCredentialSubmission: ReauthenticationBackend {
    /// Returns only the fixture result; opens no browser and submits no real request.
    func reauthenticate(with method: ReauthMethod, observer: any SignInFinishObserver) async throws(ReauthFailure) -> ReauthOutcome {
        .deviceReplaced
    }
}
