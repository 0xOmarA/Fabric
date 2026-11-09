import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTextLayout
import FabricUI
import FabricVoIP
import Foundation
import Testing

/// The Settings window over the production composition (DESIGN.md 3.24): its account rows follow the registry and a
/// guest's upgrade, its app-wide rows apply only what changed and follow the window, its row is kept in the window's
/// preferences, the camera is kept by device for every account, and Agents reads and writes what the app holds.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SettingsWindowCompositionTests {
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
        local.change { $0.downloadLimit = 5_242_880 }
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
        listing.rows = [listing.rows[0]]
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
        _ = controller.panes.view(for: .privacyAndSecurity)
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
        let suite = "fabric-settings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let kept = DefaultsSettingsMemory(defaults: defaults)
        kept.lastRow = .account(open.account.key)
        kept.remember(.devices, of: open.account.key)
        let read = DefaultsSettingsMemory(defaults: defaults)
        let row = read.lastRow
        let tab = read.tab(of: open.account.key)
        defaults.removePersistentDomain(forName: suite)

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

    /// Account Information says the email and phone list could not be read when `GET /account/3pid` fails, instead of
    /// telling the account it has none.
    @Test func failedAddressReadIsNotShownAsNoAddresses() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.transport.answer(.get, "/_matrix/client/v3/account/3pid", status: 500, body: #"{"errcode":"M_UNKNOWN","error":"down"}"#)

        // Act
        open.window.openSettings(.account(open.account.key, tab: .accountInformation))
        let controller = try #require(open.window.settings)
        _ = controller.panes.view(for: .account(open.account.key, tab: .accountInformation))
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
