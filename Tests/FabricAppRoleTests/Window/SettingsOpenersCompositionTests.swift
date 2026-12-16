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
import FabricTestStore
import FabricUI
import Foundation
import Testing

/// Who and what Settings opens on, over the production composition (DESIGN.md 3.24): the opener's account or the main
/// window's for the panes that belong to one account; the kept account row across the registry's first answer; the
/// account menu's and the profile menu's items; the panes of an account whose session is not open; Storage's figures
/// for every account; Agents read again when chosen; and the account form's actions and failed writes.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SettingsOpenersCompositionTests {
    /// A second account the registry lists before the window's.
    static let ben = try! AccountKey("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")

    /// Launches over one room, then lets the registry's listing and the session opener be scripted: Ben's row (no store
    /// of its own) is listed before the window's account unless `benFirst` is false.
    static func launch(
        benFirst: Bool = true, access: TokenAccess = .member, prepare: @escaping (AppScene, RegisteredAccount) async throws -> Void = { _, _ in }
    ) async throws -> (OpenWindow, ScriptedAccounts, WindowProcessParts) {
        let listing = ScriptedAccounts()
        let open = try await OpenWindow.launch(rooms: 1, access: access) { scene, account in
            let registry = try await AccountRegistry.open(scene.paths, writer: .app, profile: .host, signals: LocalOnlySignals())
            let row = try await registry.create(
                NewRegistration(key: ben, userId: try UserId("@ben:fabric.test"), deviceId: try DeviceId("BENDEVICE"), homeserver: account.homeserver))
            await registry.close()
            listing.rows = benFirst ? [row, account] : [account, row]
            try await prepare(scene, account)
        }
        let parts = try #require(open.window.processParts)
        return (open, listing, parts)
    }

    /// The window's parts with the registry's listing `listing`, and the given opener, sign-in and departure.
    static func parts(
        _ parts: WindowProcessParts, listing: ScriptedAccounts, openSession: ((AccountKey) async -> AccountSession?)? = nil,
        addAccount: (() -> Void)? = nil, leaveAccount: ((AccountKey, LeaveKind) async -> Bool)? = nil,
        guestRemoval: ((AccountKey) async -> GuestRemovalConfirmation)? = nil, guestUpgrades: GuestUpgradeSlot? = nil
    ) -> WindowProcessParts {
        WindowProcessParts(
            bannerActions: parts.bannerActions, damagedFiles: parts.damagedFiles, drafts: parts.drafts, reauthentication: parts.reauthentication,
            devicePreferences: parts.devicePreferences, agentApps: parts.agentApps, accounts: { .listed(listing.rows) },
            refreshAccounts: parts.refreshAccounts, openSession: openSession ?? { _ in nil }, addAccount: addAccount ?? parts.addAccount, leaveAccount: leaveAccount ?? parts.leaveAccount,
            guestRemoval: guestRemoval ?? parts.guestRemoval, departures: parts.departures, guestUpgrades: guestUpgrades ?? parts.guestUpgrades)
    }

    /// With Ben listed first, ⌘, (Settings on the last pane) from the window that shows the launch account opens
    /// Notifications for that account, not the first; a destination that names Ben (a verification notice) opens Privacy &
    /// Security for Ben.
    @Test func perAccountPanesOpenOnTheOpenersAccount() async throws {
        // Arrange
        let (open, listing, parts) = try await Self.launch()
        open.window.processParts = Self.parts(parts, listing: listing)
        open.window.perform(.settings)
        let model = try #require(open.window.settings?.model)
        await open.scene.settle { model.accounts.count == 2 }
        let fromTheWindow = model.chosenAccount?.key

        // Act
        open.window.navigate(to: .settings(.privacyAndSecurity, account: Self.ben))
        let named = model.chosenAccount?.key
        let pane = model.pane
        await open.close()

        // Assert
        #expect(model.accounts.first?.key == Self.ben)
        #expect(fromTheWindow == open.account.key)
        #expect(named == Self.ben)
        #expect(pane == .privacyAndSecurity)
    }

    /// A relaunch restores the second account's kept account row although its session is not open: the pane list's first
    /// rows (the open sessions, before the registry answers) do not say it signed out, so the row stays chosen and kept.
    /// The account is signed in for real (its registry row and store), since the launch forgets the kept row of an
    /// account the registry does not list as signed in or signing in.
    @Test func keptAccountRowSurvivesTheRegistrysFirstAnswer() async throws {
        // Arrange
        let listing = ScriptedAccounts()
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            let second = try await scene.signInSecondAccount()
            listing.rows = [account, second]
            scene.preferences.settingsMemory.lastRow = .account(second.key)
        }
        let parts = try #require(open.window.processParts)
        open.window.processParts = Self.parts(parts, listing: listing)

        // Act
        open.window.openSettings(open.window.settingsModel.pane)
        let model = try #require(open.window.settings?.model)
        await open.scene.settle { model.accounts.count == 2 }
        let pane = model.pane
        let kept = open.scene.preferences.settingsMemory.lastRow
        await open.close()

        // Assert
        #expect(pane == .account(AppScene.secondAccount, tab: .accountInformation))
        #expect(kept == .account(AppScene.secondAccount))
    }

    /// The account menu's Add Account… opens the sign-in, its Settings… and the profile menu's Settings… open the shown
    /// account's row on the tab it showed last, Update your status opens the Set a status dialog over the window and
    /// leaves Settings where it was, and Sign Out… opens Account Information.
    @Test func accountAndProfileMenusLandOnTheirRows() async throws {
        // Arrange
        let (open, listing, parts) = try await Self.launch(benFirst: false)
        let calls = SettingsCalls()
        open.window.processParts = Self.parts(parts, listing: listing, addAccount: { calls.signIns += 1 })
        let key = open.account.key
        let window = open.window
        window.settingsModel.select(.account(key, tab: .devices))
        let accountMenu = window.accountMenu().items
        let profileMenu = window.profileMenu().items
        let add = try #require(accountMenu.first { $0.action == #selector(MainWindowController.addAccountFromMenu(_:)) })
        let profileSettings = profileMenu.filter { $0.action == FabricMenuAction.openSettings.selector }
        let status = profileMenu.filter { $0.action == #selector(MainWindowController.openStatusSettings(_:)) }
        let leave = profileMenu.filter { $0.action == #selector(MainWindowController.openDepartureSettings(_:)) }

        // Act
        window.addAccountFromMenu(add)
        window.openAccountsSettings(nil)
        let settingsPane = window.settingsModel.pane
        window.openStatusSettings(nil)
        let statusPane = window.settingsModel.pane
        let dialog = if case .setStatus? = window.form?.kind { true } else { false }
        window.closeForm()
        window.settingsModel.select(.account(key, tab: .serverSettings))
        window.openDepartureSettings(nil)
        let leavePane = window.settingsModel.pane
        await open.close()

        // Assert
        #expect(calls.signIns == 1)
        #expect(window.settingsModel.presence == .open)
        #expect(profileSettings.count == 1)
        #expect(status.count == 1)
        #expect(leave.count == 1)
        #expect(settingsPane == .account(key, tab: .devices))
        #expect(statusPane == .account(key, tab: .devices))
        #expect(dialog)
        #expect(leavePane == .account(key, tab: .accountInformation))
    }

    /// Reopening the account menu shows the saved status and retains the edit action for VoiceOver.
    @Test func profileStatusShowsTheSavedMessageUntilCleared() async throws {
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let window = open.window
        let presence = try #require(window.session?.settings.presence)
        let action = #selector(MainWindowController.openStatusSettings(_:))
        _ = await presence.setStatus("In a meeting")
        let saved = window.profileMenu().items.first { $0.action == action }
        _ = await presence.setStatus("")
        let cleared = window.profileMenu().items.first { $0.action == action }
        await open.close()
        #expect(saved?.title == "In a meeting")
        #expect(saved?.accessibilityLabel() == "Update your status, In a meeting")
        #expect(cleared?.title == "Update your status")
    }

    /// The profile menu's head, the account's name over its user ID and its presence line, is Slack's account header in
    /// the menu card, as tall as all its lines (A67: the card's one-line row cut "Online" off after the user ID).
    @Test func theProfileMenusHeadShowsEveryLineInTheCard() async throws {
        // Arrange
        let (open, _, _) = try await Self.launch(benFirst: false)
        let menu = open.window.profileMenu()

        // Act
        let head = menu.items.first
        head?.subtitle = "@ben:example.org\nOnline"
        let rows = MenuCardLayout.rows(of: menu, width: 300)
        await open.close()

        // Assert
        #expect(head?.identifier == MenuCard.person)
        #expect((rows.first?.frame.height ?? 0) > 46, "\(String(describing: rows.first))")
    }

    /// Choosing the row of an account whose session is not open opens that session once, however often its pane draws
    /// meanwhile; the pane says it is opening until then, then draws the account's models, or says the account cannot be
    /// opened.
    @Test func paneOfAnAccountWhoseSessionIsNotOpenOpensItOnce() async throws {
        // Arrange
        let (open, listing, parts) = try await Self.launch(benFirst: false)
        let session = open.session
        let calls = SettingsCalls()
        open.window.processParts = Self.parts(parts, listing: listing) { key in
            calls.opened.append(key)
            return key == session.surface.key ? session : nil
        }
        open.window.openedSessions = { [] }
        open.window.openSettings(.appearance)
        let panes = try #require(open.window.settings?.panes)

        // Act
        let first = panes.paneState(of: open.account.key)
        let again = panes.paneState(of: open.account.key)
        let benFirst = panes.paneState(of: Self.ben)
        await open.scene.settle { calls.opened.count == 2 }
        _ = await open.scene.rest()
        let ready = panes.paneState(of: open.account.key)
        let benAfter = panes.paneState(of: Self.ben)
        let opens = calls.opened
        await open.close()

        // Assert
        #expect(Self.isOpening(first))
        #expect(Self.isOpening(again))
        #expect(Self.isOpening(benFirst))
        #expect(Self.models(ready)?.session === session)
        #expect(Self.isUnavailable(benAfter))
        #expect(opens.sorted { $0.rawValue < $1.rawValue } == [open.account.key, Self.ben].sorted { $0.rawValue < $1.rawValue })
    }

    /// The real pane shows the selected account opening and then unavailable if its session cannot open.
    @Test func messagesAndMediaUsesTheSelectedAccountsSessionStatus() async throws {
        // Arrange
        let (open, listing, parts) = try await Self.launch(benFirst: false) { scene, _ in
            scene.parts.activityLinesOffered = true
        }
        let calls = SettingsCalls()
        open.window.processParts = Self.parts(parts, listing: listing) { key in
            calls.opened.append(key)
            return nil
        }
        open.window.openSettings(.appearance)
        let controller = try #require(open.window.settings)
        await open.scene.settle { controller.model.accounts.count == 2 }
        controller.model.chooseAccount(Self.ben)

        // Act
        let opening = controller.panes.activitySectionChoice()
        await open.scene.settle { Self.isUnavailable(controller.panes.paneState(of: Self.ben)) }
        let refused = controller.panes.activitySectionChoice()
        let selection = controller.model.chosenAccount?.key
        await open.close()

        // Assert
        #expect(Self.activityWaitingLine(opening) == SettingsCopy.accountLoading)
        #expect(Self.activityWaitingLine(refused) == SettingsCopy.accountUnavailable)
        #expect(selection == Self.ben)
        #expect(calls.opened == [Self.ben])
    }

    /// Reads a waiting line only if a real account remains selected.
    static func activityWaitingLine(_ choice: ActivityLinesSectionChoice) -> String? {
        if case .account(.waiting(let line)) = choice { line } else { nil }
    }

    /// Storage reads every listed account's store, also one whose panes were never built, when Settings opens straight on
    /// Storage: the window's account shows its store's own figure, and Ben, whose store this Mac cannot open, says so in
    /// place of a figure instead of measuring for ever.
    @Test func storageReadsEveryAccountsStoreWithoutItsPanes() async throws {
        // Arrange
        let (open, listing, parts) = try await Self.launch(benFirst: false)
        open.window.processParts = Self.parts(parts, listing: listing)

        // Act
        open.window.openSettings(.storage)
        let panes = try #require(open.window.settings?.panes)
        let model = try #require(open.window.settings?.model)
        await open.scene.settle { model.accounts.count == 2 }
        _ = panes.storageFigures()
        await open.scene.settle { panes.storageFigures().allSatisfy { $0.store != .measuring } }
        let figures = panes.storageFigures()
        let built = panes.accountModels(Self.ben)
        await open.close()

        // Assert
        #expect(figures.map(\.account.key) == [open.account.key, Self.ben])
        #expect((figures.first?.used ?? 0) > 0)
        #expect(figures.last?.store == .unavailable)
        #expect(figures.last?.used == nil)
        #expect(built == nil)
    }

    /// A request recorded after Settings opened is listed and counted once the person chooses Agents.
    @Test func agentsAreReadAgainWhenChosen() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let process = try #require(open.composition.process)
        open.window.openSettings(.notifications)
        let controller = try #require(open.window.settings)
        let agents = controller.panes.agents
        await open.scene.settle { agents.facts.apps != .reading }
        let before = agents.facts.pendingRequests
        let fields = AccessRequestFields(
            identity: ClientIdentity(
                code: .signed(team: TeamIdentifier("Q6L2SF6YDW"), identifier: SigningIdentifier("com.anthropic.claude-code")), kind: .commandLineAgent,
                displayName: "Claude Code", iconPath: nil),
            teamName: "Anthropic PBC", declaredName: nil, code: try #require(RequestCode("K7Q-42F")), activationHash: Array(repeating: 7, count: 32))
        let keys = [AccessKeyring(account: open.account.key, source: CustodianAccessSealing(custodian: process.environment.custodian))]
        _ = try await open.scene.settled(throwing: { try await process.agentStore.recordAccessRequest(fields, macs: fields.macs(under: keys)) })

        // Act
        controller.model.select(SettingsPaneRow.pane(.agents))
        await open.scene.settle { agents.facts.pendingRequests == 1 && controller.model.badges.pendingAgentRequests == 1 }
        let after = agents.facts.pendingRequests
        await open.close()

        // Assert
        #expect(before == 0)
        #expect(after == 1)
    }

    /// A full account's form on a legacy server draws Change Password… and Sign Out…; Sign Out… asks first, naming the
    /// message keys the account's store holds that no trusted backup holds (EI 1.11), and, once confirmed, signs the
    /// account out through the process, and cancelling it signs nothing out.
    @Test func accountFormDrawsAndCarriesOutItsAccountActions() async throws {
        // Arrange
        let (open, listing, parts) = try await Self.launch(benFirst: false) { scene, _ in Self.answerLegacyFacts(scene) }
        let calls = SettingsCalls()
        open.window.processParts = Self.parts(parts, listing: listing, leaveAccount: { key, departure in
            calls.left.append(key.rawValue + (departure == .signOut ? "" : " guest"))
            return true
        })
        let key = open.account.key
        open.window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(open.window.settings?.panes)
        _ = panes.content(for: .account(key, tab: .accountInformation))
        let form = try #require(panes.accountModels(key)?.form)
        await open.scene.settle { form.facts.password != .unknown }
        let facts = form.facts

        let risk = try #require(await SignOutRisk.read(from: open.session.surface.readers))

        // Act
        open.scene.prompts.confirmation = .cancelled
        form.perform(.signOut)
        await open.commandsSettled()
        let afterCancel = calls.left
        open.scene.prompts.confirmation = .confirmed
        form.perform(.signOut)
        await open.commandsSettled()
        let asked = open.scene.prompts.confirmations
        await open.close()

        // Assert
        #expect(facts.password == .change)
        #expect(facts.signOut)
        #expect(facts.createAccount == false)
        #expect(afterCancel.isEmpty)
        #expect(calls.left == [key.rawValue])
        #expect(asked == Array(repeating: AppCopy.signOutQuestion(open.account.userId.rawValue, risk: risk), count: 2))
    }

    /// Signing out the second account (Ben) asks about Ben's own keys, never the shown account's: with no session of
    /// Ben's open, the question says Fabric couldn't check Ben's keys or Ben's unsent messages, although the shown account's store answers that
    /// it holds none; and it names Ben by the user ID the Settings rows know. The window lists Ben as signed in, as the
    /// Settings rows do (in the app both are the registry's rows; this registry still has Ben's row being created), since
    /// only an account the window lists has a live UI scope to ask through.
    @Test func signingOutAnotherAccountAsksAboutThatAccountsKeys() async throws {
        // Arrange
        let (open, listing, parts) = try await Self.launch(benFirst: false) { scene, _ in Self.answerLegacyFacts(scene) }
        let calls = SettingsCalls()
        open.window.processParts = Self.parts(parts, listing: listing, leaveAccount: { key, _ in
            calls.left.append(key.rawValue)
            return true
        })
        open.window.openSettings(.account(open.account.key, tab: .accountInformation))
        let model = try #require(open.window.settings?.model)
        await open.scene.settle { model.accounts.count == 2 }
        let shownRisk = try #require(await SignOutRisk.read(from: open.session.surface.readers))
        open.scene.prompts.confirmation = .confirmed
        open.window.signedInAccounts = listing.rows

        // Act
        open.window.askToLeave(Self.ben, guest: false)
        await open.commandsSettled()
        let asked = open.scene.prompts.confirmations
        await open.close()

        // Assert
        #expect(asked == [AppCopy.signOutQuestion("@ben:fabric.test", risk: nil, unsent: .unreadable)])
        #expect(asked != [AppCopy.signOutQuestion("@ben:fabric.test", risk: shownRisk, unsent: .unreadable)])
        #expect(calls.left == [Self.ben.rawValue])
    }

    /// Two clicks on Sign Out… before the question shows (the keys at risk are read from the store between the click
    /// and the question) ask once and sign out once; once that departure has run, Sign Out… asks again.
    @Test func signOutClickedTwiceAsksOnce() async throws {
        // Arrange
        let (open, listing, parts) = try await Self.launch(benFirst: false) { scene, _ in Self.answerLegacyFacts(scene) }
        let calls = SettingsCalls()
        open.window.processParts = Self.parts(parts, listing: listing, leaveAccount: { key, _ in
            calls.left.append(key.rawValue)
            return true
        })
        let key = open.account.key
        open.window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(open.window.settings?.panes)
        _ = panes.content(for: .account(key, tab: .accountInformation))
        let form = try #require(panes.accountModels(key)?.form)
        open.scene.prompts.confirmation = .confirmed

        // Act
        form.perform(.signOut)
        form.perform(.signOut)
        await open.commandsSettled()
        let asked = open.scene.prompts.confirmations.count
        let left = calls.left
        form.perform(.signOut)
        await open.commandsSettled()
        let askedAgain = open.scene.prompts.confirmations.count
        await open.close()

        // Assert
        #expect(asked == 1)
        #expect(left == [key.rawValue])
        #expect(askedAgain == 2)
    }

    /// A guest's form draws Remove Guest Account… (which asks the guest question) and, with W14.11's sheet registered,
    /// Create Account…, which opens that sheet for the guest.
    @Test func guestFormDrawsRemoveAndCreateAccount() async throws {
        // Arrange
        let (open, listing, parts) = try await Self.launch(benFirst: false, access: .guest)
        let upgrades = GuestUpgradeSlot()
        let presenter = RecordingUpgrades()
        upgrades.register(presenter)
        open.window.processParts = Self.parts(parts, listing: listing, leaveAccount: { _, _ in true }, guestUpgrades: upgrades)
        let key = open.account.key
        open.window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(open.window.settings?.panes)
        _ = panes.content(for: .account(key, tab: .accountInformation))
        let form = try #require(panes.accountModels(key)?.form)
        let facts = form.facts

        // Act
        form.perform(.createAccount)
        open.scene.prompts.confirmation = .cancelled
        form.perform(.signOut)
        await open.commandsSettled()
        let asked = open.scene.prompts.confirmations.map(\.message)
        await open.close()

        // Assert
        #expect(facts.account.isGuest)
        #expect(facts.signOut)
        #expect(facts.createAccount)
        #expect(facts.password == nil)
        #expect(presenter.shown == [key])
        #expect(asked == [AppCopy.removeGuestQuestion.message])
    }

    /// Remove Guest Account… on a signed-in guest asks with "Leave conversations", checked by default, and removes the
    /// guest leaving its conversations or not as the box was left (ES 1.4.7); a guest whose upgrade is unresolved is
    /// asked with the sentence that names the account it may already have and no box, and its removal leaves nothing;
    /// while its upgrade still runs, nothing is asked.
    @Test func removeGuestAccountOffersLeaveConversationsAndWordsAnInterruptedUpgrade() async throws {
        // Arrange
        let (open, listing, parts) = try await Self.launch(benFirst: false, access: .guest)
        let calls = SettingsCalls()
        let standing = GuestStandingScript()
        open.window.processParts = Self.parts(
            parts, listing: listing,
            leaveAccount: { key, departure in
                if case .removeGuest(let leave) = departure {
                    calls.left.append(key.rawValue + (leave ? " leaving" : " staying"))
                }
                return true
            },
            guestRemoval: { _ in standing.next })
        let key = open.account.key
        let user = open.account.userId.rawValue
        open.window.openSettings(.account(key, tab: .accountInformation))
        open.scene.prompts.confirmation = .confirmed

        // Act
        standing.next = .guest(leaveConversations: .offered)
        open.window.askToLeave(key, guest: true)
        await open.commandsSettled()
        open.scene.prompts.optionAnswer = false
        open.window.askToLeave(key, guest: true)
        await open.commandsSettled()
        standing.next = .interruptedUpgrade
        open.window.askToLeave(key, guest: true)
        await open.commandsSettled()
        standing.next = .unavailable
        open.window.askToLeave(key, guest: true)
        await open.commandsSettled()
        let asked = open.scene.prompts.confirmations
        let options = open.scene.prompts.options
        await open.close()

        // Assert
        let server = String(user.split(separator: ":", maxSplits: 1).last ?? "")
        #expect(asked == [AppCopy.removeGuestQuestion, AppCopy.removeGuestQuestion, AppCopy.removeInterruptedGuestQuestion(user: user, server: server)])
        #expect(options == [AppCopy.leaveConversationsOption, AppCopy.leaveConversationsOption])
        #expect(AppCopy.leaveConversationsOption.isOn)
        #expect(calls.left == [key.rawValue + " leaving", key.rawValue + " staying", key.rawValue + " staying"])
    }

    /// While a guest's upgrade attempt runs, Remove Guest Account… is disabled with "Creating your account…" (3.24.2);
    /// once it ended, the button is offered again the next time Account Information draws.
    @Test func removeGuestAccountIsDisabledWhileTheUpgradeRuns() async throws {
        // Arrange
        let (open, listing, parts) = try await Self.launch(benFirst: false, access: .guest)
        let standing = GuestStandingScript()
        standing.next = .unavailable
        open.window.processParts = Self.parts(parts, listing: listing, guestRemoval: { _ in standing.next })
        let key = open.account.key
        open.window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(open.window.settings?.panes)

        // Act
        _ = panes.content(for: .account(key, tab: .accountInformation))
        let form = try #require(panes.accountModels(key)?.form)
        await open.scene.settle { form.facts.removalBlocked }
        let whileRunning = form.facts.removalBlocked
        standing.next = .guest(leaveConversations: .offered)
        _ = panes.content(for: .account(key, tab: .accountInformation))
        await open.scene.settle { !form.facts.removalBlocked }
        let afterwards = form.facts.removalBlocked
        await open.close()

        // Assert
        #expect(whileRunning)
        #expect(!afterwards)
    }

    /// A name the server refuses to change returns the field to the stored name and says why under it, with Try Again
    /// repeating the write.
    @Test func failedNameWriteRestoresTheRowAndSaysWhy() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in Self.answerLegacyFacts(scene) }
        open.scene.transport.answer(.put, pathPrefix: "/_matrix/client/v3/profile/", status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"no"}"#)
        let key = open.account.key
        open.window.openSettings(.account(key, tab: .accountInformation))
        let panes = try #require(open.window.settings?.panes)
        _ = panes.content(for: .account(key, tab: .accountInformation))
        let form = try #require(panes.accountModels(key)?.form)
        _ = await open.scene.rest()
        let stored = form.facts.displayName

        // Act
        form.perform(.setName("Ava Chen"))
        await open.scene.settle { form.facts.failure(of: .name) != nil }
        let failure = form.facts.failure(of: .name)
        let shown = form.facts.displayName
        await open.close()

        // Assert
        #expect(failure?.row == .name)
        #expect(failure?.retry == .setName("Ava Chen"))
        #expect(failure?.sentence.hasPrefix(AccountFormCopy.nameFailed) == true)
        #expect(shown == stored)
    }

    /// Blocked people reads as loading until the ignore list is read, then lists it; blocking the account's own user is
    /// refused with a line that says why and offers no Try Again.
    @Test func blockedPeopleSayLoadingAndARefusedBlock() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let key = open.account.key
        open.window.openSettings(.privacyAndSecurity)
        let panes = try #require(open.window.settings?.panes)
        _ = panes.content(for: .privacyAndSecurity)
        let privacy = try #require(panes.accountModels(key)?.privacy)
        let atFirst = privacy.facts.blocked
        await open.scene.settle { privacy.facts.blocked != .loading }
        let read = privacy.facts.blocked

        // Act
        privacy.perform(.block(open.account.userId.rawValue))
        await open.scene.settle { privacy.facts.blockFailure != nil }
        let failure = privacy.facts.blockFailure
        await open.close()

        // Assert
        #expect(atFirst == .loading)
        #expect(read == .listed([]))
        #expect(failure == BlockFailure(sentence: PrivacyCopy.blockSelf, retry: nil))
    }

    /// Answers the server facts reads as a legacy server of v1.16 with no capability withheld.
    static func answerLegacyFacts(_ scene: AppScene) {
        scene.transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.16"]}"#)
        scene.transport.answer(.get, "/_matrix/client/v3/capabilities", status: 200, body: #"{"capabilities":{}}"#)
        scene.transport.answer(.get, "/_matrix/client/v1/auth_metadata", status: 404, body: #"{"errcode":"M_UNRECOGNIZED","error":"Unrecognized request"}"#)
    }

    /// Whether `state` is opening.
    static func isOpening(_ state: SettingsAccountPaneState) -> Bool {
        if case .opening = state { true } else { false }
    }

    /// Whether `state` is unavailable.
    static func isUnavailable(_ state: SettingsAccountPaneState) -> Bool {
        if case .unavailable = state { true } else { false }
    }

    /// The models of a ready `state`.
    static func models(_ state: SettingsAccountPaneState) -> SettingsAccountModels? {
        if case .ready(let models) = state { models } else { nil }
    }
}

/// What the scripted parts were asked to do.
@MainActor
final class SettingsCalls {
    /// Sign-ins asked for.
    var signIns = 0
    /// Sessions opened, by account.
    var opened: [AccountKey] = []
    /// Departures carried out: the account, with " guest" for a guest.
    var left: [String] = []
}

/// W14.11's Create an Account sheet as a test records it.
@MainActor
final class RecordingUpgrades: GuestUpgradePresenting {
    /// The accounts whose upgrade was asked for.
    var shown: [AccountKey] = []

    /// Records the request.
    func presentUpgrade(of account: AccountKey) {
        shown.append(account)
    }
}

/// What the guest removal question reads next, as a test sets it.
@MainActor
private final class GuestStandingScript {
    /// The answer.
    var next = GuestRemovalConfirmation.guest(leaveConversations: .offered)
}
