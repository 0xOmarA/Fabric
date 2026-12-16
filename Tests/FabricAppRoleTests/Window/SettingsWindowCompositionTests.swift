import AppKit
import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricComponents
import FabricCore
import FabricNotify
import FabricPlatform
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricTextLayout
import FabricUI
import FabricVoIP
import FabricWork
import Foundation
import Testing

/// The Settings window over the production composition (DESIGN.md 3.24): its account rows follow the registry and a
/// guest's upgrade, its app-wide rows apply only what changed and follow the window, its row is kept in the window's
/// preferences, the camera is kept by device for every account, and Agents reads and writes what the app holds.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SettingsWindowCompositionTests {
    /// Preferences fits its parent, gives way to the next dialog, and restores focus on dismissal.
    @Test func settingsFitsTheMainWindowAndRestoresFocus() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let main = try #require(open.window.window as? ShellWindow)
        let composer = try #require(open.window.pane.composer?.textView)
        _ = main.makeFirstResponder(composer)

        // Act
        open.window.openSettings(.appearance)
        let settings = try #require(open.window.settings?.window as? SheetWindow)
        let attached = main.presentedSheet === settings
        // The overlay leaves the title bar above Preferences and the side margin below it.
        let drop = (AppKitFormLayout.Modal.overlayTop - AppKitFormLayout.Modal.overlaySide) / 2
        let centered = abs(main.frame.midX - settings.frame.midX) < 1 && abs(main.frame.midY - drop - settings.frame.midY) < 1
        let dimmed = main.frameView?.subviews.contains { $0 is ModalScrimView } == true
        main.setContentSize(ShellWindow.minimumSize)
        settings.layoutIfNeeded()
        let fits = main.frame.contains(settings.frame.insetBy(dx: -15, dy: -15))
        let compact = open.window.settings?.columns.list.view.isHidden == true
        _ = open.window.showUtility(ReferenceDialog.make(title: "Child", content: NSView(), size: CGSize(width: 300, height: 200)))
        let child = try #require(settings.presentedSheet)
        settings.performClose(nil)
        let held = main.presentedSheet === settings && SheetWindow.exposedDialog(settings) === child && settings.alphaValue == 0
        child.performClose(nil)
        let returned = settings.alphaValue > 0 && settings.presentedSheet == nil
        settings.performClose(nil)
        let removed = main.attachedSheet == nil && main.frameView?.subviews.contains { $0 is ModalScrimView } == false
        let focused = main.firstResponder === composer
        await open.close()

        // Assert
        #expect(attached && centered && dimmed && fits && compact)
        #expect(held && returned && removed && focused)
    }

    /// A text size between Settings' steps (View › Bigger twice from Slack's 15 pt: 18 pt) survives a change of another
    /// app-wide row, and once View › Bigger changes the size with Settings kept (24 pt), the slider shows that size's
    /// nearest step.
    @Test func anotherRowsChangeKeepsTheWindowsTextSize() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.perform(.bigger)
        open.window.perform(.bigger)
        open.window.openSettings(.messagesAndMedia)
        let local = try #require(open.window.settings?.panes.local)
        let shownAtOpen = local.values.textScale

        // Act
        local.change { $0.downloadLimit = 20_971_520 }
        let afterOtherRow = open.window.textLayout.style.textSize.points
        for _ in 0..<3 {
            open.window.perform(.bigger)
        }
        let followed = local.values.textScale
        local.change { $0.downloadLimit = 0 }
        let afterSecondRow = open.window.textLayout.style.textSize.points
        await open.close()

        // Assert
        #expect(shownAtOpen == .size17)
        #expect(afterOtherRow == 18)
        #expect(followed == .size21)
        #expect(afterSecondRow == 24)
    }

    /// The pane list holds every signed-in account the registry lists, in its order, also one the window never showed,
    /// with the Account pop-up; when the registry changes (`accountsChanged`), the rows follow it, and an account that
    /// left it goes. The registry's listing is scripted after the launch, so the second account's row is not retired by
    /// the runtime for its missing store while the test reads it.
    @Test func paneListFollowsTheRegistry() async throws {
        // Arrange
        let ben = try AccountKey("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        let listing = ScriptedAccounts()
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            let registry = try await AccountRegistry.open(scene.paths, writer: .app, profile: .host, signals: LocalOnlySignals())
            let row = try await registry.create(
                NewRegistration(key: ben, userId: try UserId("@ben:fabric.test"), deviceId: try DeviceId("BENDEVICE"), homeserver: account.homeserver))
            await registry.close()
            listing.rows = [account, row]
        }
        let process = try #require(open.composition.process)
        let parts = try #require(open.window.processParts)
        open.window.processParts = WindowProcessParts(
            bannerActions: parts.bannerActions, damagedFiles: parts.damagedFiles, drafts: parts.drafts, reauthentication: parts.reauthentication,
            devicePreferences: parts.devicePreferences, agentApps: parts.agentApps, accounts: { .listed(listing.rows) }, openSession: parts.openSession,
            addAccount: parts.addAccount, departures: parts.departures)
        open.window.openSettings(.notifications)
        let model = try #require(open.window.settings?.model)
        await open.scene.settle { model.accounts.count == 2 }
        let listed = model.accounts.map(\.key)
        let benName = model.accounts.last?.displayName
        let popUp = model.showsAccountPopUp

        // Act
        listing.rows = [try checked(0, of: listing.rows, "the listing's rows")]
        process.signals.post(.accountsChanged)
        await open.scene.settle { model.accounts.count == 1 }
        let remaining = model.accounts.map(\.key)
        await open.close()

        // Assert
        #expect(listed == [open.account.key, ben])
        #expect(benName == nil)
        #expect(popUp)
        #expect(remaining == [open.account.key])
    }

    /// A guest's upgrade (its registry row becoming a member's) draws a member's Settings without a relaunch: the
    /// account row loses "Guest", Privacy & Security its guest line, and Account Information gains the email and phone
    /// card, whose list is read again (the test moves only the registry row, so the account still holds a guest's token
    /// and the read ends refused rather than listed).
    @Test func aGuestsUpgradeDrawsAMembersSettings() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: .guest)
        open.scene.transport.answer(.get, "/_matrix/client/v1/auth_metadata", status: 404, body: #"{"errcode":"M_UNRECOGNIZED","error":"Unrecognized request"}"#)
        let key = open.account.key
        open.window.openSettings(.privacyAndSecurity)
        let controller = try #require(open.window.settings)
        _ = controller.panes.content(for: .privacyAndSecurity)
        let models = try #require(controller.panes.accountModels(key))
        _ = await open.scene.rest()
        let guestBefore = models.privacy.facts.account.isGuest
        let rowBefore = controller.model.accounts.first?.isGuest
        let contactsBefore = models.form.facts.contacts
        let registry = try #require(open.composition.process?.registry)
        guard case .found(let row) = try await registry.account(key) else {
            Issue.record("the guest has no row")
            await open.close()
            return
        }

        // Act
        _ = try await registry.transitionAccess(key, from: row.sequence, to: .member)
        await open.scene.settle {
            !models.privacy.facts.account.isGuest && controller.model.accounts.first?.isGuest == false && models.form.facts.contacts != .loading
        }
        let contactsAfter = models.form.facts.contacts
        await open.close()

        // Assert
        #expect(guestBefore)
        #expect(rowBefore == true)
        #expect(contactsBefore == nil)
        #expect(contactsAfter != nil)
        #expect(contactsAfter != .loading)
    }

    /// The chosen row is kept in the window's preferences, so the Settings model a relaunch builds over them opens on it.
    @Test func chosenRowIsKeptInTheWindowsPreferences() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.openSettings(.calls)

        // Act
        open.window.settingsModel.select(SettingsPaneRow.pane(.storage))
        let relaunched = SettingsModel(memory: open.scene.preferences.settingsMemory)
        await open.close()
        let defaults = try #require(UserDefaults(suiteName: try TestScratch.newDefaultsDomain(named: "settings")))
        let kept = DefaultsSettingsMemory(defaults: defaults)
        kept.lastRow = .account(open.account.key)
        kept.remember(.devices, of: open.account.key)
        let read = DefaultsSettingsMemory(defaults: defaults)
        let row = read.lastRow
        let tab = read.tab(of: open.account.key)

        // Assert
        #expect(relaunched.pane == .storage)
        #expect(row == .account(open.account.key))
        #expect(tab == .devices)
    }

    /// The camera Settings pins is kept in the window's preferences and applies to every account's session, also one
    /// opened after it was pinned; System Default unpins it everywhere.
    @Test func pinnedCameraIsKeptAndAppliesToEverySession() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.preferences.pinnedCamera = "CAM-STUDIO"
        }
        let atLaunch = open.session.calls.devices.camera
        open.window.openSettings(.calls)
        let local = try #require(open.window.settings?.panes.local)
        let shown = local.values.camera

        // Act
        local.change { $0.camera = nil }
        let kept = open.scene.preferences.pinnedCamera
        let applied = open.session.calls.devices.camera
        await open.close()

        // Assert
        #expect(atLaunch == .pinned(uniqueID: "CAM-STUDIO"))
        #expect(shown == "CAM-STUDIO")
        #expect(kept == nil)
        #expect(applied == .systemDefault)
    }

    /// Settings › Calls lists the cameras and shows the capture permissions of the window's capture parts (the scene's
    /// fixed Mac), never the Mac the test runs on, and reads the permissions without asking for either.
    @Test func callsPaneReadsTheWindowsCapturePartsNeverTheMac() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)

        // Act
        open.window.openSettings(.calls)
        let local = try #require(open.window.settings?.panes.local)
        let facts = local.facts
        let asked = open.scene.capture.access.asked
        await open.close()

        // Assert
        #expect(facts.cameras == SceneCapture.cameras)
        #expect(facts.camera == .allowed)
        #expect(facts.microphone == .notAsked)
        #expect(asked == ["read camera", "read microphone"])
    }

    /// Agents shows the stored agent-access preference and keeps a change; Copy Setup puts the set-up with this bundle's
    /// helper on the pasteboard.
    @Test func agentsPaneReadsAndKeepsAgentAccessAndCopiesTheSetup() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let preferences = try #require(open.composition.process?.preferences)
        _ = try await open.scene.settled(throwing: { try await preferences.setAgentAccess(.off) })
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("fabric-test-\(UUID().uuidString)"))
        open.window.pane.pasteboard = pasteboard
        open.window.openSettings(.agents(request: nil))
        let agents = try #require(open.window.settings?.panes.agents)
        await open.scene.settle { agents.facts.access != .reading && agents.facts.apps != .reading }
        let read = agents.facts

        // Act
        agents.perform(.enable(true))
        await open.scene.settle(untilAsync: { (try? await preferences.agentAccess()) == .known(.on) })
        let stored = try await open.scene.settled(throwing: { try await preferences.agentAccess() })
        let shown = agents.facts
        agents.perform(.copySetup(0))
        let copied = pasteboard.string(forType: .string)
        await open.close()

        // Assert
        #expect(read.access == .known(false))
        #expect(read.apps == .listed([]))
        #expect(stored == .known(.on))
        #expect(shown.access == .known(true))
        #expect(shown.accessWriteFailed == false)
        #expect(copied == "claude mcp add --scope user fabric -- \"\(open.scene.parts.agentHelperPath)\"")
    }

    /// An agent's pending request is listed by its measured name, counted on the Agents row and, when its notice opened
    /// Settings, selected.
    @Test func pendingAgentRequestIsListedCountedAndSelected() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let process = try #require(open.composition.process)
        let fields = AccessRequestFields(
            identity: ClientIdentity(
                code: .signed(team: TeamIdentifier("Q6L2SF6YDW"), identifier: SigningIdentifier("com.anthropic.claude-code")), kind: .commandLineAgent,
                displayName: "Claude Code", iconPath: nil),
            teamName: "Anthropic PBC", declaredName: nil, code: try #require(RequestCode("K7Q-42F")), activationHash: Array(repeating: 7, count: 32))
        let keys = [AccessKeyring(account: open.account.key, source: CustodianAccessSealing(custodian: process.environment.custodian))]
        _ = try await open.scene.settled(throwing: { try await process.agentStore.recordAccessRequest(fields, macs: fields.macs(under: keys)) })

        // Act
        open.window.openSettings(.agents(request: RequestCode("K7Q-42F")))
        let controller = try #require(open.window.settings)
        let agents = controller.panes.agents
        await open.scene.settle { agents.facts.pendingRequests == 1 && controller.model.badges.pendingAgentRequests == 1 }
        let facts = agents.facts
        await open.close()

        // Assert
        #expect(facts.apps == .listed([AgentAppRow(id: "K7Q-42F", name: "Claude Code", status: AgentsCopy.waiting, request: "K7Q-42F")]))
        #expect(facts.selectedRequest == "K7Q-42F")
    }

    /// Settings › Agents opened from the menu, with no notice (agent access 4.4 step 7): the waiting request is listed
    /// with nothing chosen and so no Review…; choosing its row makes it the chosen one, whose Review… opens its
    /// approval sheet.
    @Test func choosingAWaitingRowOffersItsReviewWithoutTheNotice() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let process = try #require(open.composition.process)
        _ = try await open.scene.settled(throwing: { try await AgentRequestFixture.record(in: process, for: open.account.key, publishing: true) })
        open.window.openSettings(.agents(request: nil))
        let agents = try #require(open.window.settings?.panes.agents)
        await open.scene.settle { agents.facts.pendingRequests == 1 }
        let opened = agents.facts

        // Act
        agents.perform(.choose(AgentRequestFixture.code))
        await open.scene.settle { agents.facts.selectedRequest == AgentRequestFixture.code }
        let chosen = agents.facts.selectedRequest
        guard case .listed(let rows) = agents.facts.apps else {
            Issue.record("the apps are not listed: \(agents.facts.apps)")
            await open.close()
            return
        }
        let review = rows.first { $0.id == chosen }?.review
        if let review {
            agents.perform(review)
        }
        await open.scene.settle { agents.facts.approval != nil }
        let sheet = agents.facts.approval
        await open.close()

        // Assert
        #expect(opened.selectedRequest == nil)
        #expect(review == .review(AgentRequestFixture.code))
        #expect(sheet?.code == AgentRequestFixture.code)
    }

    /// Review… on one waiting program and then on another while the first read is held: the sheet shown is the second
    /// program's, the one the person asked for last, and the first read landing after it changes nothing. Before, the
    /// first read's sheet replaced the second's, naming a program the person had moved away from.
    @Test func aReviewReadThatEndsLastNeverReplacesALaterReviewsSheet() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let process = try #require(open.composition.process)
        _ = try await open.scene.settled(throwing: { try await AgentRequestFixture.record(in: process, for: open.account.key, publishing: true) })
        _ = try await open.scene.settled(throwing: { try await AgentRequestFixture.recordSecond(in: process, for: open.account.key) })
        open.window.openSettings(.agents(request: nil))
        let settings = try #require(open.window.settings)
        let agents = settings.panes.agents
        await open.scene.settle { agents.facts.pendingRequests == 2 }
        let held = HeldFirstPass()
        settings.panes.reviewRead = { await held.pass() }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        agents.perform(.review(AgentRequestFixture.code))
        await open.scene.settle { held.gate.waiting == 1 }
        agents.perform(.review(AgentRequestFixture.secondCode))
        await open.scene.settle { agents.facts.approval != nil }
        let later = agents.facts.approval?.code

        // Act
        held.gate.release()
        await open.scene.settle { held.firstLanded }
        _ = await open.scene.rest()
        let shown = agents.facts.approval?.code
        await open.close()

        // Assert
        #expect(later == AgentRequestFixture.secondCode)
        #expect(shown == AgentRequestFixture.secondCode)
    }

    /// Show in Conversation on an activity row closes the activity sheet and opens the row's conversation in the main
    /// window (C-279).
    @Test func showInConversationOpensTheRowsConversation() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2)
        let target = open.rooms[1]
        open.window.openSettings(.agents(request: nil))
        let panes = try #require(open.window.settings?.panes)
        let agents = panes.agents
        let place = AgentActivityPlace(account: open.account.key, room: target)
        panes.activityPage = { _, _ in
            var entry = AgentActivityEntry(
                id: 7, at: nil, app: "Example App", account: "@paper:example.org", action: "Read messages", conversation: "Planning", result: "Done")
            entry.place = place
            return AgentActivityPage(entries: [entry], more: false, apps: [AgentActivityApp(id: "first", name: "Example App")])
        }
        agents.perform(.showActivity(nil))
        await open.scene.settle { agents.facts.activity?.entries.first?.place == place }

        // Act
        agents.perform(.showInConversation(place))
        await open.scene.settle { open.session.shownRoom == target }
        let sheet = agents.facts.activity
        await open.close()

        // Assert
        #expect(sheet == nil)
    }

    /// Choosing an app clears the old page and its cursor immediately, so Show More cannot overtake the new first page.
    @Test func activityPagingWaitsForTheSelectedAppsFirstPage() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.openSettings(.agents(request: nil))
        let panes = try #require(open.window.settings?.panes)
        let agents = panes.agents
        let held = HeldFirstPass()
        let apps = [AgentActivityApp(id: "first", name: "First App"), AgentActivityApp(id: "second", name: "Second App")]
        var reads: [AgentActivityRequest] = []
        panes.activityPage = { request, _ in
            reads.append(request)
            if request.filter == "second", request.before == .max { await held.pass() }
            let id: Int64 = request.filter == "first" ? 42 : request.before == .max ? 25 : 9
            let entry = AgentActivityEntry(
                id: id, at: nil, app: request.filter ?? "All Apps", account: AgentActivityCopy.noAccount,
                action: "List accounts", conversation: AgentActivityCopy.noConversation, result: "Done")
            return AgentActivityPage(entries: [entry], more: request.before == .max, apps: apps)
        }
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        agents.perform(.showActivity("first"))
        await open.scene.settle { agents.facts.activity?.entries.map(\.id) == [42] }

        // Act
        agents.perform(.filterActivity("second"))
        await open.scene.settle { held.gate.waiting == 1 }
        agents.perform(.moreActivity)
        let whileHeld = agents.facts.activity
        let requestedWhileHeld = reads
        held.gate.release()
        await open.scene.settle { agents.facts.activity?.entries.map(\.id) == [25] }
        agents.perform(.moreActivity)
        await open.scene.settle { agents.facts.activity?.entries.map(\.id) == [25, 9] }
        let afterPaging = agents.facts.activity
        await open.close()

        // Assert
        #expect(whileHeld?.filter == "second" && whileHeld?.rows == .reading)
        #expect(whileHeld?.cursorForMore == nil)
        #expect(requestedWhileHeld == [.init(filter: "first", before: .max), .init(filter: "second", before: .max)])
        #expect(reads.last == .init(filter: "second", before: 25))
        #expect(afterPaging?.entries.map(\.app) == ["second", "second"])
    }

    /// An older page that cannot be read leaves every row already shown where it was, says so under them, and keeps
    /// Show More, which reads the same older page again and adds it under the rows (C-186: one failed page replaced the
    /// rows with the sheet's read error, and Try Again started again from the newest page).
    @Test func aFailedOlderPageKeepsTheRowsShownAndShowMoreReadsItAgain() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.openSettings(.agents(request: nil))
        let panes = try #require(open.window.settings?.panes)
        let agents = panes.agents
        let apps = [AgentActivityApp(id: "first", name: "First App")]
        var reads: [AgentActivityRequest] = []
        panes.activityPage = { request, _ in
            reads.append(request)
            if request.before != .max, reads.count == 2 { return nil }
            let id: Int64 = request.before == .max ? 25 : 9
            let entry = AgentActivityEntry(
                id: id, at: nil, app: "first", account: AgentActivityCopy.noAccount, action: "List accounts",
                conversation: AgentActivityCopy.noConversation, result: "Done")
            return AgentActivityPage(entries: [entry], more: request.before == .max, apps: apps)
        }
        agents.perform(.showActivity("first"))
        await open.scene.settle { agents.facts.activity?.entries.map(\.id) == [25] }

        // Act
        agents.perform(.moreActivity)
        await open.scene.settle { agents.facts.activity?.failedMore == true }
        let afterTheFailure = agents.facts.activity
        agents.perform(.moreActivity)
        await open.scene.settle { agents.facts.activity?.entries.map(\.id) == [25, 9] }
        let afterShowMore = agents.facts.activity
        await open.close()

        // Assert
        #expect(afterTheFailure?.entries.map(\.id) == [25])
        #expect(afterTheFailure?.cursorForMore == 25)
        #expect(reads.map(\.before) == [.max, 25, 25])
        #expect(afterShowMore?.failedMore == false)
    }

    /// Words typed in the activity sheet's search show only the rows whose cells hold them; while no row read so far
    /// does, the sheet reads older pages by itself, so a conversation used once long ago is found without paging by
    /// hand; clearing the words shows every row again (C-278: an app pop-up and no search).
    @Test func aSearchReadsOlderActivityUntilARowHoldsItsWords() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.openSettings(.agents(request: nil))
        let panes = try #require(open.window.settings?.panes)
        let agents = panes.agents
        var reads: [AgentActivityRequest] = []
        panes.activityPage = { request, _ in
            reads.append(request)
            let newest = request.before == .max
            let entry = AgentActivityEntry(
                id: newest ? 25 : 9, at: nil, app: "first", account: AgentActivityCopy.noAccount, action: "Read messages",
                conversation: newest ? "Lobby" : "Budget review", result: "Done")
            return AgentActivityPage(entries: [entry], more: newest, apps: [AgentActivityApp(id: "first", name: "First App")])
        }
        agents.perform(.showActivity(nil))
        await open.scene.settle { agents.facts.activity?.entries.map(\.id) == [25] }

        // Act
        agents.perform(.searchActivity("budget"))
        await open.scene.settle { agents.facts.activity?.shown.map(\.id) == [9] && agents.facts.activity?.loadingMore == false }
        let found = agents.facts.activity
        agents.perform(.searchActivity(""))
        let cleared = agents.facts.activity?.shown.map(\.id)
        await open.close()

        // Assert
        #expect(reads.map(\.before) == [.max, 25])
        #expect(found?.shown.map(\.conversation) == ["Budget review"])
        #expect(found?.searchedPages == 1)
        #expect(cleared == [25, 9])
    }

    /// Show Activity… is answered before the activity sheet opens, which it does on the next turn of the main queue, with
    /// an empty search even after an earlier search (F5: the sheet's search field taking the keyboard inside an assistive
    /// press made AppKit answer it as failed).
    @Test func showActivityOpensTheSheetAfterThePressIsAnswered() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.openSettings(.agents(request: nil))
        let panes = try #require(open.window.settings?.panes)
        let agents = panes.agents
        panes.activityPage = { _, _ in AgentActivityPage(entries: [], more: false, apps: []) }
        agents.perform(.showActivity(nil))
        await open.scene.settle { agents.facts.activity?.rows == .listed([], more: false) }
        agents.perform(.searchActivity("budget"))
        agents.perform(.closeActivity)

        // Act
        agents.perform(.showActivity(nil))
        let duringThePress = agents.facts.activity
        await open.scene.settle { agents.facts.activity != nil }
        let afterATurn = agents.facts.activity
        await open.close()

        // Assert
        #expect(duringThePress == nil)
        #expect(afterATurn?.search == "")
    }

    /// A settings write that lands while the activity sheet's first page is being read leaves that read current: the page
    /// shows when it comes (C-277: every kept write moved the activity read on, and the sheet stayed on "Reading…" for
    /// good, with nothing to try again).
    @Test func aSettingsWriteWhileTheActivityIsReadKeepsItsFirstPage() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.openSettings(.agents(request: nil))
        let panes = try #require(open.window.settings?.panes)
        let agents = panes.agents
        let held = HeldFirstPass()
        panes.activityPage = { _, _ in
            await held.pass()
            let entry = AgentActivityEntry(
                id: 42, at: nil, app: "First App", account: AgentActivityCopy.noAccount, action: "List accounts",
                conversation: AgentActivityCopy.noConversation, result: "Done")
            return AgentActivityPage(entries: [entry], more: false, apps: [])
        }
        let base = panes.agentChanges
        var written = 0
        panes.agentChanges = SettingsAgentParts(
            access: base.access, keepAccess: base.keepAccess, apps: base.apps, setScope: { _, _ in
                written += 1
                return true
            })
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        agents.perform(.showActivity(nil))
        await open.scene.settle { held.gate.waiting == 1 }

        // Act
        agents.perform(.setScope("first-app", .readOnly))
        await open.scene.settle { written == 1 && !agents.facts.changeFailed }
        held.gate.release()
        await open.scene.settle { agents.facts.activity?.entries.map(\.id) == [42] }
        let shown = agents.facts.activity
        await open.close()

        // Assert
        #expect(written == 1)
        #expect(shown?.entries.map(\.id) == [42], "the sheet stayed on \(String(describing: shown?.rows))")
    }

    /// A cache measurement already in progress stops being current as soon as a new measurement starts.
    @Test func mediaMeasurementRejectsEarlierOutstandingReads() {
        // Arrange
        var reads = ReadOrder()

        // Act
        let old = reads.begin()
        let new = reads.begin()

        // Assert
        #expect(!reads.isLatest(old))
        #expect(reads.isLatest(new))
    }

    /// Escape during an in-flight Allow: Don't Allow given while Allow is being written is ignored, so the client is
    /// approved with its grant and the card says it can read, never "Not allowed".
    @Test func escapeDuringAllowNeverTurnsTheApprovalIntoARefusal() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let process = try #require(open.composition.process)
        _ = try await open.scene.settled(throwing: { try await AgentRequestFixture.record(in: process, for: open.account.key, publishing: true) })
        open.window.openSettings(.agents(request: RequestCode(AgentRequestFixture.code)))
        let agents = try #require(open.window.settings?.panes.agents)
        await open.scene.settle { agents.facts.pendingRequests == 1 }
        agents.perform(.review(AgentRequestFixture.code))
        await open.scene.settle { agents.facts.approval != nil }
        var choice = try #require(agents.facts.approval?.initialChoice)
        choice.understood = true

        // Act
        agents.perform(.allow(AgentRequestFixture.code, choice))
        let pending = agents.facts
        agents.perform(.deny(AgentRequestFixture.code))
        await open.scene.settle { agents.facts.approval == nil && agents.facts.pendingRequests == 0 }
        let rows = agents.facts.apps
        let snapshot = try await open.scene.settled(throwing: { try await AgentAccessRegistry.open(process.system.paths, profile: .app).snapshot() })
        let settled = agents.facts
        await open.close()

        // Assert
        #expect(pending.approvalSaving && pending.submittedApproval == choice)
        #expect(!settled.approvalSaving && settled.submittedApproval == nil)
        #expect(snapshot.clients.map(\.decision) == [.approved])
        #expect(snapshot.grants.count == 1)
        #expect(rows.withoutDetails == .listed([AgentAppRow(id: AgentRequestFixture.identity.key.hex, name: "Claude Code", status: AgentsCopy.canRead)]))
    }

    /// Review… while no agent has published its catalog says "Fabric's agent hasn't started yet."; once the agent has
    /// published it, the next read of the apps takes the line away without another Review….
    @Test func agentNotStartedGoesOnceTheAgentPublishesItsCatalog() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let process = try #require(open.composition.process)
        _ = try await open.scene.settled(throwing: { try await AgentRequestFixture.record(in: process, for: open.account.key, publishing: false) })
        open.window.openSettings(.agents(request: RequestCode(AgentRequestFixture.code)))
        let agents = try #require(open.window.settings?.panes.agents)
        await open.scene.settle { agents.facts.pendingRequests == 1 }
        agents.perform(.review(AgentRequestFixture.code))
        await open.scene.settle { agents.facts.agentNotStarted }
        let beforePublishing = agents.facts.agentNotStarted

        // Act
        _ = try await open.scene.settled(throwing: { try await AgentRequestFixture.publish(in: process) })
        agents.perform(.reread)
        await open.scene.settle { !agents.facts.agentNotStarted }
        let afterPublishing = agents.facts
        await open.close()

        // Assert
        #expect(beforePublishing)
        #expect(afterPublishing.agentNotStarted == false)
        #expect(afterPublishing.approval == nil)
        #expect(afterPublishing.selectedRequest == AgentRequestFixture.code)
    }

    /// "New abilities to review" through Settings › Agents (AA 4.2): an app approved for Read and Send whose agent now
    /// offers joining is listed with new abilities; choosing its row offers Review…, which opens the review of its new
    /// abilities; Don't Allow closes it and writes nothing, so the app's grant rows stay as they were and the row still
    /// asks for a review; Allow on the next review extends the grant's consent to joining, so the row reads "Can read
    /// and send" again.
    @Test func newAbilitiesAreReviewedFromTheAgentsPane() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let process = try #require(open.composition.process)
        _ = try await open.scene.settled(throwing: { try await AgentRequestFixture.record(in: process, for: open.account.key, publishing: true) })
        open.window.openSettings(.agents(request: RequestCode(AgentRequestFixture.code)))
        let agents = try #require(open.window.settings?.panes.agents)
        await open.scene.settle { agents.facts.pendingRequests == 1 }
        agents.perform(.review(AgentRequestFixture.code))
        await open.scene.settle { agents.facts.approval != nil }
        var sendAndRead = try #require(agents.facts.approval?.initialChoice)
        sendAndRead.readAndSend = true
        sendAndRead.understood = true
        agents.perform(.allow(AgentRequestFixture.code, sendAndRead))
        let client = AgentRequestFixture.identity.key.hex
        await open.scene.settle { agents.facts.apps.withoutDetails == .listed([AgentAppRow(id: client, name: "Claude Code", status: AgentsCopy.canReadAndSend)]) }
        _ = try await open.scene.settled(throwing: { try await AgentRequestFixture.publish(in: process, joining: true) })
        let widenedRow = AgentAppRow(id: client, name: "Claude Code", status: AgentsCopy.newAbilities, newAbilities: true)
        agents.perform(.reread)
        await open.scene.settle { agents.facts.apps.withoutDetails == .listed([widenedRow]) }
        let beforeReview = try await open.scene.settled(throwing: { try await AgentAccessRegistry.open(process.system.paths, profile: .app).snapshot() })

        // Act
        agents.perform(.choose(client))
        await open.scene.settle { agents.facts.selectedRequest == client }
        let review = widenedRow.review
        agents.perform(try #require(review))
        await open.scene.settle { agents.facts.approval != nil }
        let reviewSheet = agents.facts.approval
        agents.perform(.deny(client))
        await open.scene.settle { agents.facts.approval == nil }
        let afterDeny = agents.facts
        let rowsAfterDeny = try await open.scene.settled(throwing: { try await AgentAccessRegistry.open(process.system.paths, profile: .app).snapshot() })
        agents.perform(try #require(review))
        await open.scene.settle { agents.facts.approval != nil }
        var extended = try #require(agents.facts.approval?.initialChoice)
        extended.understood = true
        agents.perform(.allow(client, extended))
        await open.scene.settle { agents.facts.approval == nil && agents.facts.apps.withoutDetails != .listed([widenedRow]) && agents.facts.apps != .reading }
        let afterAllow = agents.facts
        let consented = try await open.scene.settled(throwing: { try await Self.consentedClasses(in: process, of: AgentRequestFixture.identity.key) })
        await open.close()

        // Assert
        #expect(review == .reviewAbilities(client))
        #expect(reviewSheet?.subject == .newAbilities)
        #expect(reviewSheet?.code == client)
        #expect(afterDeny.approvalFailed == false)
        #expect(afterDeny.apps.withoutDetails == .listed([widenedRow]))
        #expect(rowsAfterDeny == beforeReview)
        #expect(afterAllow.approvalFailed == false)
        #expect(afterAllow.apps.withoutDetails == .listed([AgentAppRow(id: client, name: "Claude Code", status: AgentsCopy.canReadAndSend)]))
        #expect(consented == [[.read, .converse, .membership]])
    }

    /// The classes each of `client`'s grants consents to, as the agent reads them: the registry's rows opened under the
    /// accounts' keys and checked against the Keychain anchor.
    static func consentedClasses(in process: AppProcess, of client: ClientKey) async throws -> [Set<ActionClass>] {
        let snapshot = try await AgentAccessRegistry.open(process.system.paths, profile: .app).snapshot()
        let anchor = KeychainGrantAnchor(backend: process.system.keychain, item: process.system.namespace.grantAnchorItem)
        let contents = try anchor.contents()
        let sealing = CustodianAccessSealing(custodian: process.environment.custodian)
        guard case .verified(let set) = GrantVerifier.verify(snapshot, anchor: .success(contents), sealing: sealing) else {
            Issue.record("the grants do not verify against the anchor")
            return []
        }
        return (set.grants[client] ?? []).map(\.body.consentedClasses)
    }

    /// Account Information says the email and phone list could not be read when `GET /account/3pid` fails, instead of
    /// telling the account it has none.
    @Test func failedAddressReadIsNotShownAsNoAddresses() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.transport.answer(.get, "/_matrix/client/v3/account/3pid", status: 500, body: #"{"errcode":"M_UNKNOWN","error":"down"}"#)

        // Act
        open.window.openSettings(.account(open.account.key, tab: .accountInformation))
        let controller = try #require(open.window.settings)
        _ = controller.panes.content(for: .account(open.account.key, tab: .accountInformation))
        let models = try #require(controller.panes.accountModels(open.account.key))
        await open.scene.settle { models.form.facts.contacts == .failed }
        let contacts = models.form.facts.contacts
        await open.close()

        // Assert
        #expect(contacts == .failed)
    }
}

/// The registry's signed-in accounts as a test scripts them.
@MainActor
final class ScriptedAccounts {
    /// The rows, in registry order.
    var rows: [RegisteredAccount] = []
}

/// Claude Code's pending request in the app's `agent.sqlite`, MAC'd under the account's sealing key as the agent writes
/// it, and the catalog summary a running agent publishes.
enum AgentRequestFixture {
    /// The request's code.
    static let code = "K7Q-42F"
    /// The requesting client.
    static let identity = ClientIdentity(
        code: .signed(team: TeamIdentifier("Q6L2SF6YDW"), identifier: SigningIdentifier("com.anthropic.claude-code")), kind: .commandLineAgent,
        displayName: "Claude Code", iconPath: nil)

    /// Records the request for `account` in `process`'s `agent.sqlite`, and the agent's catalog when `publishing`.
    static func record(in process: AppProcess, for account: AccountKey, publishing: Bool) async throws {
        let fields = AccessRequestFields(
            identity: identity, teamName: "Anthropic PBC", declaredName: nil, code: try #require(RequestCode(code)), activationHash: Array(repeating: 7, count: 32))
        let keys = [AccessKeyring(account: account, source: CustodianAccessSealing(custodian: process.environment.custodian))]
        try await process.agentStore.recordAccessRequest(fields, macs: fields.macs(under: keys))
        if publishing {
            try await publish(in: process)
        }
    }

    /// The second request's code.
    static let secondCode = "M3P-77R"
    /// The second requesting client.
    static let secondIdentity = ClientIdentity(
        code: .signed(team: TeamIdentifier("Q6L2SF6YDW"), identifier: SigningIdentifier("org.example.second-agent")), kind: .commandLineAgent,
        displayName: "Second Agent", iconPath: nil)

    /// Records a second program's request for `account` in `process`'s `agent.sqlite`, as `record` does the first's.
    static func recordSecond(in process: AppProcess, for account: AccountKey) async throws {
        let fields = AccessRequestFields(
            identity: secondIdentity, teamName: "Example", declaredName: nil, code: try #require(RequestCode(secondCode)),
            activationHash: Array(repeating: 8, count: 32))
        let keys = [AccessKeyring(account: account, source: CustodianAccessSealing(custodian: process.environment.custodian))]
        try await process.agentStore.recordAccessRequest(fields, macs: fields.macs(under: keys))
    }

    /// Publishes a catalog of reading and sending in `process`'s `agent.sqlite`, as a running agent does at its start;
    /// with `joining`, a later release's catalog that also joins conversations.
    static func publish(in process: AppProcess, joining: Bool = false) async throws {
        let digest = try #require(CatalogDigest(bytes: Array(repeating: joining ? 4 : 3, count: 32)))
        let join = CatalogSummaryTool(name: "join_conversation", title: "Join Conversation", classes: [.membership], files: .noFiles, kind: .command)
        try await process.agentStore.publishCatalogSummary(
            CatalogSummary(
                digest: digest, build: BuildStamp(bytes: [1]),
                tools: [
                    CatalogSummaryTool(name: "read_messages", title: "Read Messages", classes: [.read], files: .noFiles, kind: .query),
                    CatalogSummaryTool(name: "send_message", title: "Send Message", classes: [.converse], files: .noFiles, kind: .command),
                ] + (joining ? [join] : [])))
    }
}
