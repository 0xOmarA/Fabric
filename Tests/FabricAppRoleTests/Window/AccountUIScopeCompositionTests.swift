import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Foundation
import Testing
@testable import FabricPresentation

/// Everything the window shows or asks for an account belongs to that account's UI scope (`AccountUIScope`, DESIGN.md
/// 3.19), through the production composition: when the account leaves, every window, sheet, alert, question and
/// presentation still on its way goes or is refused at once, and the account that stays keeps all of its own. The oracles
/// are the scopes' registrations and refusals, the window's sheets and windows, the viewers' and call surfaces' counts
/// and the prompts the scene holds open.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountUIScopeCompositionTests {
    /// The second account's space, which Space Details shows.
    static let space = try! RoomId("!space-two:fabric.test")

    /// With the first account (B) and the second (A) signed in, A shows one of every kind of account UI: a View Source
    /// window and a View Source read still in flight, Join Room's form, a verification window, Space Details, a person's
    /// profile card, a re-authentication still being prepared, Send Anyway's warning about a verified person, a Quick Look
    /// window, a call window and Settings' Privacy & Security with its Enter Recovery Key sheet, while B keeps its own View
    /// Source window, Quick Look window, Send Anyway warning and Block Someone sheet. A is removed while the window shows
    /// it: every one of A's goes (the late read and the late re-authentication show nothing, Settings drops A's panes),
    /// the window moves on to B, and none of B's closes.
    @Test func everyKindOfAccountUIOfALeavingAccountGoesAndTheOtherAccountsStays() async throws {
        // Arrange
        let others = WindowAccountSwitchTests.others
        let kept = SignedOutAccountCompositionTests.image("$kept:fabric.test", media: "kept", in: try RoomId("!room0:fabric.test"))
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, extra: [kept]) { scene, _ in
            let second = try await scene.signInSecondAccount()
            try await scene.join(
                others.enumerated().map { SceneRoom(room: $0.element, name: "Other \($0.offset)") }
                    + [SceneRoom(room: Self.space, name: "Second Space", children: [others[0]])], in: second.key)
            try await scene.sync(
                [
                    .text("$a-text:fabric.test", in: others[0], body: "for the second account", at: 1_700_000_200_000),
                    SignedOutAccountCompositionTests.image("$a-image:fabric.test", media: "shown", in: others[0]),
                ], in: second.key)
            try await VerificationCompositionTests.placeRequest(in: scene, account: second)
            SignedOutAccountCompositionTests.answerDownloads(of: "kept", on: scene.transport)
            SignedOutAccountCompositionTests.answerDownloads(of: "shown", on: scene.transport)
        }
        let window = open.window
        let prompts = open.scene.prompts
        prompts.holds = true
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        let first = open.session
        let firstKey = TimelineKey(account: open.account.key, room: open.rooms[0], thread: .main)
        try await SignedOutAccountCompositionTests.showSource(in: open.rooms[0], of: open.account.key, open: open)
        window.pane.openRow(try SignedOutAccountCompositionTests.mediaRow("$kept:fabric.test", in: window), in: firstKey)
        await open.scene.settle { window.statistics.mediaFilesOpened == 1 }
        window.pane.perform(.sendAnyway, on: try Self.heldRow("first-held", naming: "Bo"), in: firstKey)

        window.navigate(to: .room(AppScene.secondAccount, .room(others[0]), via: []))
        await open.scene.settle {
            window.session?.surface.key == AppScene.secondAccount && SignedOutAccountCompositionTests.shownMediaRow("$a-image:fabric.test", in: window) != nil
        }
        let second = try #require(window.session)
        let secondKey = TimelineKey(account: AppScene.secondAccount, room: others[0], thread: .main)
        await open.scene.settle { window.verificationSheet.model != nil }
        await Self.waitUntilOwned(AppScene.secondAccount, in: open)
        await open.scene.settle { second.callPeer == .known(others[0], .user(AppScene.alice)) && window.conversation != .none }
        window.perform(.startVoiceCall)
        try await open.scene.waitForIntent("sync.sendRoomEvent", of: AppScene.secondAccount, feed: second.surface.feed)
        await open.scene.settle { second.calls.live[others[0]] != nil && second.calls.coordinator.windowRooms == [others[0]] }
        let message = try #require(window.timeline.displayed.first { if case .message = $0.content { true } else { false } })
        let shown = window.sources.count
        window.pane.perform(.viewSource, on: message, in: secondKey)
        await open.scene.settle { window.sources.count == shown + 1 }
        let sourceGate = HeldGate()
        window.sourceRead = { actions, event in
            await sourceGate.pass()
            return await actions.source(of: event)
        }
        window.pane.perform(.viewSource, on: message, in: secondKey)
        await open.scene.settle { sourceGate.waiting == 1 }
        window.pane.openRow(try SignedOutAccountCompositionTests.mediaRow("$a-image:fabric.test", in: window), in: secondKey)
        await open.scene.settle { window.statistics.mediaFilesOpened == 2 }
        window.pane.perform(.sendAnyway, on: try Self.heldRow("second-held", naming: "Ava"), in: secondKey)
        open.scene.transport.answer(.get, "/_matrix/client/v3/publicRooms", status: 200, body: #"{"chunk":[]}"#)
        window.perform(.joinRoom)
        let reauthenticationGate = HeldGate()
        window.reauthenticationPreparation = { _, _ in
            await reauthenticationGate.pass()
            return .notNeeded
        }
        window.presentReauthentication()
        await open.scene.settle { reauthenticationGate.waiting == 1 }
        window.showSpaceDetails(Self.space)
        await open.scene.settle { window.details.form == .sheet }
        window.showProfileCard(of: AppScene.alice, in: second, at: CGPoint(x: 10, y: 10))
        await open.scene.settle { window.details.card != nil }
        window.openSettings(.privacyAndSecurity, account: AppScene.secondAccount)
        let panes = try #require(window.settings?.panes)
        let secondPanes = try await Self.models(of: AppScene.secondAccount, in: panes, open: open)
        let firstPanes = try await Self.models(of: open.account.key, in: panes, open: open)
        secondPanes.privacy.showSheet(.encryption(.enterRecovery))
        firstPanes.privacy.showSheet(.block("@bo:fabric.test"))
        let before = (
            second.ui.presented, first.ui.presented, window.sources.map(\.account), window.form?.account, window.details.account,
            window.statistics.sourcesShown, second.ui.inFlight
        )

        // Act
        try await SignedOutAccountCompositionTests.retireTheSecondAccount(in: open)
        await open.scene.settle { window.session?.surface.key == open.account.key }
        sourceGate.release()
        reauthenticationGate.release()
        await open.commandsSettled()
        await open.scene.settle(untilAsync: { await second.calls.registry.sessions().isEmpty })
        let after = (
            second.ui.presented, second.ui.isLive, second.ui.inFlight, Set(second.ui.refusals), first.ui.presented, window.sources.map(\.account),
            window.statistics.sourcesShown
        )
        let sheets = (window.form == nil, window.verificationSheet.model == nil, window.details.form, window.details.account)
        let questions = (prompts.open(Self.question("Ava")).count, prompts.open(Self.question("Bo")).count)
        let viewers = (second.viewing.quickLookWindows, first.viewing.quickLookWindows)
        let calls = (second.calls.coordinator.isShutDown, second.calls.coordinator.windowRooms, first.calls.coordinator.isShutDown)
        let said = prompts.informations
        let card = window.details.card == nil
        let settings = (
            secondPanes.privacy.sheet, panes.accountModels(AppScene.secondAccount) == nil, window.settingsModel.accounts.map(\.key),
            window.settingsModel.chosenAccount?.key, firstPanes.privacy.sheet
        )
        await open.close()

        // Assert
        #expect(
            Set(before.0) == [
                .mediaViewers, .callSurfaces, .composerSuggestions, .sourceWindow, .verification, .question, .form, .detailsSheet, .profileCard,
                .settingsPanes,
            ])
        #expect(before.6 == 2)
        #expect(Set(before.1) == [.mediaViewers, .callSurfaces, .composerSuggestions, .sourceWindow, .question, .settingsPanes])
        #expect(before.2 == [open.account.key, AppScene.secondAccount])
        #expect(before.3 == AppScene.secondAccount)
        #expect(before.4 == AppScene.secondAccount)
        #expect(after.0.isEmpty)
        #expect(after.1 == false)
        #expect(after.2 == 0)
        #expect(after.3 == [.sourceWindow, .message])
        #expect(Set(after.4) == Set(before.1))
        #expect(after.5 == [open.account.key])
        #expect(after.6 == before.5)
        #expect(sheets.0)
        #expect(sheets.1)
        #expect(sheets.2 == DetailsForm.none)
        #expect(sheets.3 == nil)
        #expect(questions.0 == 0)
        #expect(questions.1 == 1)
        #expect(viewers.0 == 0)
        #expect(viewers.1 == 1)
        #expect(calls.0)
        #expect(calls.1.isEmpty)
        #expect(calls.2 == false)
        #expect(!said.contains(AppCopy.reauthenticationNotNeeded))
        #expect(card)
        #expect(settings.0 == nil)
        #expect(settings.1)
        #expect(settings.2 == [open.account.key])
        #expect(settings.3 == open.account.key)
        #expect(settings.4 == .block("@bo:fabric.test"))
    }

    /// Settings › Privacy & Security shows the second account's Enter Recovery Key sheet and Change Password waits on its
    /// Account Information when the account is removed: both sheets close and its panes and row go at once, the pane
    /// shows the first account under a new identity, so nothing typed for the second account reaches the first's model,
    /// whose own pane has no sheet; the rows stay without the second account once the registry cannot be read.
    @Test func settingsDropsADepartedAccountsPanesAndSheetsAtOnce() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        let model = window.settingsModel
        window.openSettings(.privacyAndSecurity, account: AppScene.secondAccount)
        let panes = try #require(window.settings?.panes)
        await open.scene.settle { model.accounts.count == 2 }
        let second = try await Self.models(of: AppScene.secondAccount, in: panes, open: open)
        let first = try await Self.models(of: open.account.key, in: panes, open: open)
        second.privacy.showSheet(.encryption(.enterRecovery))
        second.form.showPasswordSheet(.editing(newPassword: nil, other: nil))
        let before = (model.chosenAccount?.key, SettingsColumnIdentity(row: model.pane.row, account: model.chosenAccount?.key))

        // Act
        try await SignedOutAccountCompositionTests.retireTheSecondAccount(in: open)
        let after = (
            second.privacy.sheet, second.form.passwordSheet, panes.accountModels(AppScene.secondAccount) == nil, model.accounts.map(\.key),
            model.chosenAccount?.key, first.privacy.sheet, SettingsColumnIdentity(row: model.pane.row, account: model.chosenAccount?.key)
        )
        try UnreadableRegistry.make(under: open.scene.paths)
        window.settings?.showAccounts()
        await open.scene.settle { !model.accountsReadable }
        let unreadable = (model.accounts.map(\.key), model.chosenAccount?.key)
        try UnreadableRegistry.restore(under: open.scene.paths)
        await open.close()

        // Assert
        #expect(before.0 == AppScene.secondAccount)
        #expect(after.0 == nil)
        #expect(after.1 == nil)
        #expect(after.2)
        #expect(after.3 == [open.account.key])
        #expect(after.4 == open.account.key)
        #expect(after.5 == nil)
        #expect(after.6 != before.1)
        #expect(unreadable.0 == [open.account.key])
        #expect(unreadable.1 == open.account.key)
    }

    /// A session the window does not show, or whose account left, draws nothing into the window's timeline and pane: a
    /// late navigation or a leave's late confirmation of the second account leaves the first account's room and composer
    /// in place, and the window refuses to show the departed session itself (its room list stays out of the sidebar).
    @Test func aHiddenOrDepartedSessionDrawsNothingIntoTheWindow() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        let others = WindowAccountSwitchTests.others
        let first = open.session
        window.navigate(to: .room(AppScene.secondAccount, .room(others[0]), via: []))
        await open.scene.settle { window.session?.surface.key == AppScene.secondAccount && window.timeline.model?.room == others[0] }
        let second = try #require(window.session)
        window.navigate(to: .room(open.account.key, .room(open.rooms[0]), via: []))
        await open.scene.settle { window.session === first && window.timeline.model?.room == open.rooms[0] }
        let composer = window.pane.composer

        // Act
        second.show(others[1], anchor: .liveEnd, thread: .main)
        let hiddenShow = (window.timeline.model?.room, window.pane.composer === composer, second.shownRoom)
        second.showNoRoom()
        let hiddenNone = (window.pane.composer === composer, second.shownRoom)
        try await SignedOutAccountCompositionTests.retireTheSecondAccount(in: open)
        second.show(others[1], anchor: .liveEnd, thread: .main)
        second.showNoRoom()
        let shownAgain = window.show(session: second)
        await open.commandsSettled()
        let departed = (window.timeline.model?.room, window.pane.composer === composer, window.session === first)
        let refused = (shownAgain, window.sidebar.shown === first.sidebar, window.statistics.departedSessionsRefused)
        await open.close()

        // Assert
        #expect(hiddenShow.0 == open.rooms[0])
        #expect(hiddenShow.1)
        #expect(hiddenShow.2 == others[0])
        #expect(hiddenNone.0)
        #expect(hiddenNone.1 == nil)
        #expect(departed.0 == open.rooms[0])
        #expect(departed.1)
        #expect(departed.2)
        #expect(refused.0 == false)
        #expect(refused.1)
        #expect(refused.2 == 1)
    }

    /// The quit alert names both accounts, whose notifications would stop; the second account leaving while it shows
    /// takes it down, and it is asked again naming only the first, whose answer decides.
    @Test func theQuitAlertIsAskedAgainWhenAnAccountItNamesLeaves() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        let board = try #require(open.composition.process?.environment.board)
        await board.report(.problem(.sessionEnded), from: .session, account: open.account.key)
        await board.report(.problem(.sessionEnded), from: .session, account: AppScene.secondAccount)
        let asking = open.scene.begin("test.confirmQuit") { await open.composition.confirmQuit() }
        await open.scene.settle { window.quitSheet != nil }
        let first = try #require(window.quitSheet)
        let named = Self.named(by: first)

        // Act
        try await SignedOutAccountCompositionTests.retireTheSecondAccount(in: open)
        await open.scene.settle { window.statistics.quitSheets == 2 && window.quitSheet != nil }
        let again = window.quitSheet.map(Self.named(by:))
        let withdrawn = first.state
        window.quitSheet?.cancel()
        let decision = await open.scene.result(of: asking)
        await open.close()

        // Assert
        #expect(Set(named) == [open.account.key, AppScene.secondAccount])
        #expect(again == [open.account.key])
        #expect(withdrawn == .decided(.cancel))
        #expect(decision == .stay)
    }

    /// The quit alert is prepared naming both accounts, and the second account leaves after the registry was read and
    /// before the alert shows: its scope is dead, so the alert naming it is refused before it shows, and the alert that
    /// shows names only the first account, whose answer decides.
    @Test func theQuitAlertNamesNoAccountThatLeftWhileItWasPrepared() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        let board = try #require(open.composition.process?.environment.board)
        await board.report(.problem(.sessionEnded), from: .session, account: open.account.key)
        await board.report(.problem(.sessionEnded), from: .session, account: AppScene.secondAccount)
        let gate = HeldGate()
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        open.composition.quitPrepared = {
            await gate.pass()
        }
        let asking = open.scene.begin("test.confirmQuit") { await open.composition.confirmQuit() }
        await open.scene.settle { gate.waiting == 1 }

        // Act
        try await SignedOutAccountCompositionTests.retireTheSecondAccount(in: open)
        gate.release()
        await open.scene.settle { window.quitSheet != nil }
        let shown = (window.quitSheet.map(Self.named(by:)), window.statistics.quitSheets, window.scopes.accounts)
        window.quitSheet?.cancel()
        let decision = await open.scene.result(of: asking)
        await open.close()

        // Assert
        #expect(shown.0 == [open.account.key])
        #expect(shown.1 == 2)
        #expect(shown.2 == [open.account.key])
        #expect(decision == .stay)
    }

    /// The first account's results card is open, its query in the toolbar's field, when it is removed: the moment the
    /// window hears it, while the next account's session is still opening, the results card is closed and gone, the
    /// field is empty, names no account and reads nothing of the removed account's store, and the rail names no one: the
    /// account tile has no letter, tooltip or VoiceOver label, and the own avatar no name and no presence.
    @Test func theShownAccountsSearchGoesTheMomentItLeaves() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1) { scene, _ in
            let second = try await scene.signInSecondAccount()
            try await scene.join(
                WindowAccountSwitchTests.others.enumerated().map { SceneRoom(room: $0.element, name: "Other \($0.offset)") }, in: second.key)
        }
        let window = open.window
        let field = window.searchField
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let search = try #require(window.search)
        await open.scene.settled { search.search(for: "message") }
        await open.scene.settle { search.results.content?.cards.count == 2 }
        let gate = HeldGate()
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        open.composition.surfaceOpened = { account in
            if account == AppScene.secondAccount {
                await gate.pass()
            }
        }
        let registry = try #require(open.composition.process?.registry)
        let row = try #require(try await registry.accounts().first { $0.key == open.account.key })
        let rail = window.shell.rail
        await open.scene.settle { rail.profileTile.presence != nil }
        let before = (search.isOpen, field.field.stringValue, field.describer != nil, Self.railNames(rail))

        // Act
        _ = try await registry.transition(open.account.key, from: row.sequence, to: .retired(.sealingKeyLost))
        await open.scene.settle { gate.waiting == 1 && window.signedInAccounts.map(\.key) == [AppScene.secondAccount] }
        let held = (
            window.session == nil, search.isOpen, window.search == nil, field.field.stringValue, field.describer == nil,
            field.field.placeholderString
        )
        let railHeld = (Self.railNames(rail), rail.profileTile.presence)
        gate.release()
        await open.scene.settle { window.session?.surface.key == AppScene.secondAccount }
        await open.close()

        // Assert
        #expect(before.0)
        #expect(before.1 == "message")
        #expect(before.2)
        #expect(before.3.contains(open.account.userId.rawValue))
        #expect(held.0)
        #expect(!held.1)
        #expect(held.2)
        #expect(held.3 == "")
        #expect(held.4)
        #expect(held.5 == "")
        #expect(railHeld.0 == ["", "", "", "", ""])
        #expect(railHeld.1 == nil)
    }

    /// What the rail names of an account: the account tile's letter, tooltip and VoiceOver label, and the own avatar's
    /// tooltip and VoiceOver label (empty where it names nothing).
    static func railNames(_ rail: RailView) -> [String] {
        [
            rail.accountTile.accountInitial, rail.accountTile.toolTip ?? "", rail.accountTile.cell?.accessibilityLabel() ?? "",
            rail.profileTile.toolTip ?? "", rail.profileTile.cell?.accessibilityLabel() ?? "",
        ]
    }

    /// The accounts `sheet` names.
    static func named(by sheet: QuitSheetModel) -> [AccountKey] {
        guard case .asking(let content) = sheet.state else {
            return []
        }
        return content.reasons.flatMap(\.accounts).map(\.account)
    }

    /// The Settings models of `account`, once its panes are built (its session opened for them when needed).
    static func models(of account: AccountKey, in panes: SettingsPanes, open: OpenWindow) async throws -> SettingsAccountModels {
        await open.scene.settle {
            if case .ready = panes.paneState(of: account) { true } else { false }
        }
        return try #require(panes.accountModels(account))
    }

    /// Two accounts in one room: switching accounts through the account menu from the second account's room to the first
    /// account, which shows its own copy of it (the same room ID), closes the second account's details sheet, since it
    /// shows that account's notification level, star and settings, never the first's.
    @Test func anotherAccountsDetailsOfTheSameRoomCloseWhenTheWindowSwitches() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let open = try await OpenWindow.launch(rooms: 2, messages: 1) { scene, _ in
            let second = try await scene.signInSecondAccount()
            try await scene.join([SceneRoom(room: room, name: "Room 0")], in: second.key)
            try await scene.sync([.text("$shared:fabric.test", in: room, body: "the second account's copy", at: 1_700_000_200_000)], in: second.key)
        }
        let window = open.window
        try await open.showRoomWithRows(room)
        window.navigate(to: .room(AppScene.secondAccount, .room(room), via: []))
        await open.scene.settle { window.session?.surface.key == AppScene.secondAccount && window.conversation != .none }
        window.openConversationDetails()
        await open.scene.settle { window.details.form == .sheet }
        let opened = (window.details.account, window.details.room)

        // Act
        try await WindowAccountSwitchTests.choose(open.account.key, in: open)
        await open.scene.settle { window.session?.surface.key == open.account.key && window.session?.shownRoom == room }
        await open.commandsSettled()
        let after = (window.details.form, window.details.account)
        await open.close()

        // Assert
        #expect(opened.0 == AppScene.secondAccount)
        #expect(opened.1 == room)
        #expect(after.0 == DetailsForm.none)
        #expect(after.1 == nil)
    }

    /// Two navigations to the second account at once each open its surface; the one whose surface opened second finds
    /// the first one's session kept and closes its own surface, so the account has one surface, one session and one set
    /// of helpers, and both navigations show that session.
    @Test func twoConcurrentOpensOfOneAccountKeepOneSurface() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        let census = try #require(open.composition.process?.environment.resources)
        let surfaces = census.counter(AccountSurface.liveSurfaces)
        let helpers = census.counter(AppComposition.liveHelpers)
        let gate = HeldGate()
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        let opened = SurfaceOpens()
        open.composition.surfaceOpened = { account in
            guard account == AppScene.secondAccount else {
                return
            }
            opened.count += 1
            if opened.count == 1 {
                await gate.pass()
            }
        }

        // Act
        window.navigate(to: .room(AppScene.secondAccount, .room(WindowAccountSwitchTests.others[0]), via: []))
        await open.scene.settle { gate.waiting == 1 }
        window.navigate(to: .room(AppScene.secondAccount, .room(WindowAccountSwitchTests.others[1]), via: []))
        await open.scene.settle { opened.count == 2 && window.session?.surface.key == AppScene.secondAccount }
        let kept = try #require(window.session)
        gate.release()
        await open.commandsSettled()
        await open.scene.settle { surfaces.current == 2 && helpers.current == 2 }
        let after = (
            surfaces.current, helpers.current, surfaces.imbalances + helpers.imbalances, window.openedSessions().filter { $0.surface.key == AppScene.secondAccount }.count,
            window.session === kept
        )
        await open.close()

        // Assert
        #expect(after.0 == 2)
        #expect(after.1 == 2)
        #expect(after.2 == 0)
        #expect(after.3 == 1)
        #expect(after.4)
    }

    /// The registry cannot be read once the second account's surface opened: the open is not confirmed, so its surface
    /// closes, no session is kept or shown, and the navigation says the accounts cannot be read; the first account stays.
    @Test func anOpenTheRegistryCannotConfirmAgainKeepsNoSurface() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        let census = try #require(open.composition.process?.environment.resources)
        let paths = open.scene.paths
        open.composition.surfaceOpened = { account in
            if account == AppScene.secondAccount {
                try? UnreadableRegistry.make(under: paths)
            }
        }

        // Act
        window.navigate(to: .room(AppScene.secondAccount, .room(WindowAccountSwitchTests.others[0]), via: []))
        await open.scene.settle { window.statistics.unreadableAccountRefusals == 1 }
        await open.commandsSettled()
        let after = (
            window.openedSessions().map(\.surface.key), census.counter(AccountSurface.liveSurfaces).current,
            census.counter(AppComposition.liveHelpers).current, window.session?.surface.key, open.scene.prompts.informations
        )
        try UnreadableRegistry.restore(under: paths)
        await open.close()

        // Assert
        #expect(after.0 == [open.account.key])
        #expect(after.1 == 1)
        #expect(after.2 == 1)
        #expect(after.3 == open.account.key)
        #expect(after.4 == [AppCopy.accountsUnreadable])
    }

    /// Two navigations open the second account at once; the one whose surface opened second keeps its session and
    /// shows it, and the account is removed while the other closes its surface: that open hands back no session (the
    /// one it found was dropped meanwhile), so its navigation is refused and nothing of the account is shown; the
    /// window shows the first account, with one surface and one set of helpers.
    @Test func anOpenThatLostHandsBackNoSessionDroppedWhileItsSurfaceClosed() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        let census = try #require(open.composition.process?.environment.resources)
        let surfaces = census.counter(AccountSurface.liveSurfaces)
        let helpers = census.counter(AppComposition.liveHelpers)
        let opening = HeldGate()
        let closing = HeldGate()
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        let opened = SurfaceOpens()
        open.composition.surfaceOpened = { account in
            guard account == AppScene.secondAccount else {
                return
            }
            opened.count += 1
            if opened.count == 1 {
                await opening.pass()
            }
        }
        open.composition.surfaceDiscarded = { account in
            if account == AppScene.secondAccount {
                await closing.pass()
            }
        }
        window.navigate(to: .room(AppScene.secondAccount, .room(WindowAccountSwitchTests.others[0]), via: []))
        await open.scene.settle { opening.waiting == 1 }
        window.navigate(to: .room(AppScene.secondAccount, .room(WindowAccountSwitchTests.others[1]), via: []))
        await open.scene.settle { opened.count == 2 && window.session?.surface.key == AppScene.secondAccount }
        opening.release()
        await open.scene.settle { closing.waiting == 1 }

        // Act
        try await SignedOutAccountCompositionTests.retireTheSecondAccount(in: open)
        await open.scene.settle { window.session?.surface.key == open.account.key }
        closing.release()
        await open.scene.settle { window.statistics.signedOutRefusals == 1 }
        await open.commandsSettled()
        await open.scene.settle { surfaces.current == 1 && helpers.current == 1 }
        let after = (
            window.session?.surface.key, window.statistics.departedSessionsRefused, window.openedSessions().map(\.surface.key), surfaces.current,
            helpers.current, open.scene.prompts.informations
        )
        await open.close()

        // Assert
        #expect(after.0 == open.account.key)
        #expect(after.1 == 0)
        #expect(after.2 == [open.account.key])
        #expect(after.3 == 1)
        #expect(after.4 == 1)
        #expect(after.5 == [AppCopy.accountNotSignedIn])
    }

    /// The question Send Anyway asks about `name`, a verified person whose identity changed.
    static func question(_ name: String) -> String {
        MainWindowController.verifiedChangeQuestion([UserText(name)])
    }

    /// A message `transaction` the trust policy holds back for Alice, named `name` and verified, as its row shows it.
    static func heldRow(_ transaction: String, naming name: String) throws -> TimelineItem {
        let id = try TransactionId(transaction)
        var echo = OutgoingEchoItem(transaction: id, kind: .message, body: UserText("held"), phase: .blocked(.trustPolicy), queue: .waiting)
        echo.heldPeople = [HeldPerson(user: AppScene.alice, name: UserText(name), verified: true)]
        echo.heldBy = [UserText(name)]
        return TimelineItem(id: .item(.outgoing(id)), content: .outgoing(echo))
    }

    /// Waits until this process owns `account`.
    static func waitUntilOwned(_ account: AccountKey, in open: OpenWindow) async {
        guard let coordinator = open.composition.process?.runtime.coordinator else {
            Issue.record("the composition has no process")
            return
        }
        await open.scene.settle(untilAsync: { await coordinator.runtime(of: account) != nil })
    }
}

/// How many times the second account's surface opened.
@MainActor
private final class SurfaceOpens {
    /// The count.
    var count = 0
}
