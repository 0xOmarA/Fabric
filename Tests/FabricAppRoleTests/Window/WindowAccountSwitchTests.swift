import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The window's accounts in the production composition (DESIGN.md 3.3.5, 3.19, 3.29.2): the account tile's menu names
/// each signed-in account and switches the window to it, bringing back that account's list, scope and conversation
/// with its own history, which a switch never adds to; a locked account's window state swaps in and out with the
/// switch and is in place from the first frame after a relaunch; a store that cannot open shows its full page.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct WindowAccountSwitchTests {
    /// The second account's rooms.
    static let others = [try! RoomId("!other0:fabric.test"), try! RoomId("!other1:fabric.test")]

    /// Launches over two rooms of the first account and the second account with `others`, its own display name "Noor",
    /// after `prepare` wrote what else the test needs.
    static func launch(prepare: @escaping (AppScene, RegisteredAccount) async throws -> Void = { _, _ in }) async throws -> OpenWindow {
        try await OpenWindow.launch(rooms: 2) { scene, _ in
            let second = try await scene.signInSecondAccount()
            try await scene.join(others.enumerated().map { SceneRoom(room: $0.element, name: "Other \($0.offset)") }, in: second.key)
            try await scene.name(AppScene.me, "Noor", in: others[0], of: second.key)
            try await prepare(scene, second)
        }
    }

    /// Chooses `account`'s item in the account tile's menu and waits until the window shows it.
    static func choose(_ account: AccountKey, in open: OpenWindow) async throws {
        let item = try #require(open.window.accountMenu().items.first { $0.representedObject as? String == account.rawValue })
        let switches = open.window.statistics.accountSwitches
        _ = NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item)
        await open.scene.settle { open.window.statistics.accountSwitches == switches + 1 }
    }

    /// Switching through the account tile's menu brings back each account's list view and conversation, with its own
    /// Back and Forward: the second account starts with nothing shown and no history; back in the first, its
    /// conversation, its DMs view and its history are as it left them, Back walks only its own conversations, and Find in
    /// Conversation's scope did not follow the switch; back in the second, the conversation Back left it on, with Forward
    /// still offered.
    @Test func switchingAccountsRestoresEachAccountsScopeViewAndConversation() async throws {
        // Arrange
        let open = try await Self.launch()
        let window = open.window
        let first = open.account.key
        let second = AppScene.secondAccount
        try await open.showHeader(of: open.rooms[0])
        try await open.showHeader(of: open.rooms[1])
        open.session.chooseFilter(.people)
        window.header.find.performClick(nil)
        let scopedInFirst = window.toolbar.searchScope

        // Act
        try await Self.choose(second, in: open)
        let inSecond = (window.session?.surface.key, open.session.shownRoom, window.toolbar.searchScope, window.canPerform(.back))
        try await open.showHeader(of: Self.others[0])
        try await open.showHeader(of: Self.others[1])
        window.router.perform(.goBack, sender: nil)
        try await open.showHeader(of: Self.others[0])
        try await Self.choose(first, in: open)
        await open.scene.settle { window.header.content?.conversation == open.rooms[1].rawValue }
        let backInFirst = (
            open.session.shownRoom, open.session.listModel.filter, window.canPerform(.back), window.canPerform(.forward), window.toolbar.searchScope
        )
        window.router.perform(.goBack, sender: nil)
        try await open.showHeader(of: open.rooms[0])
        let afterBack = (window.session?.surface.key, open.session.shownRoom)
        try await Self.choose(second, in: open)
        await open.scene.settle { window.header.content?.conversation == Self.others[0].rawValue }
        let backInSecond = (open.session.shownRoom, window.canPerform(.back), window.canPerform(.forward))
        await open.close()

        // Assert
        #expect(scopedInFirst == .conversation(open.rooms[1].rawValue, name: "Room 1"))
        #expect(inSecond.0 == second)
        #expect(inSecond.1 == nil)
        #expect(inSecond.2 == .account)
        #expect(inSecond.3 == false)
        #expect(backInFirst.0 == open.rooms[1])
        #expect(backInFirst.1 == .people)
        #expect(backInFirst.2 && !backInFirst.3)
        #expect(backInFirst.4 == .account)
        #expect(afterBack.0 == first)
        #expect(afterBack.1 == open.rooms[0])
        #expect(backInSecond.0 == Self.others[0])
        #expect(!backInSecond.1 && backInSecond.2)
        #expect(window.statistics.accountSwitches == 3)
    }

    /// The account tile's menu titles each account by its display name with its user ID as the subtitle, and an account
    /// whose display name is not known by its user ID alone, so no item names the user ID twice; the window's account
    /// is checked, and Add Account… and Settings… follow a separator.
    @Test func accountMenuTitlesEachAccountByItsDisplayName() async throws {
        // Arrange
        let open = try await Self.launch()
        let window = open.window
        let user = AppScene.me.rawValue

        // Act
        let atLaunch = window.accountMenu()
        try await Self.choose(AppScene.secondAccount, in: open)
        let second = open.session
        await open.scene.settle { second.ownName == UserText("Noor") }
        let afterSwitch = window.accountMenu()
        await open.close()

        // Assert
        func describe(_ menu: NSMenu) -> [String] {
            menu.items.map { $0.isSeparatorItem ? "-" : "\($0.title)|\($0.subtitle ?? "")|\($0.state == .on ? "on" : "off")" }
        }
        #expect(describe(atLaunch) == ["\(user)||on", "\(user)||off", "-", "Add Account…||off", "Settings…||off"])
        #expect(describe(afterSwitch) == ["\(user)||off", "Noor|\(user)|on", "-", "Add Account…||off", "Settings…||off"])
        #expect(MainWindowController.accountSubtitle(user: user, named: true, guest: true) == "\u{2068}\(user)\u{2069} · Guest")
        #expect(MainWindowController.accountSubtitle(user: user, named: false, guest: true) == "Guest")
    }

    /// The list header's scope name in the whole account opens the account menu, as Slack's workspace name opens its
    /// workspace menu (owner-01, sidebar/025): the same items as the account tile's, for the window's account at
    /// launch and for the account a switch brings in; choosing another account there switches the window.
    @Test func listHeadersScopeNameOpensTheAccountMenu() async throws {
        // Arrange
        let open = try await Self.launch()
        let window = open.window
        let user = AppScene.me.rawValue
        func describe(_ menu: NSMenu?) -> [String] {
            (menu?.items ?? []).map { $0.isSeparatorItem ? "-" : "\($0.title)|\($0.state == .on ? "on" : "off")" }
        }

        // Act
        let atLaunch = describe(open.session.list.header.scopeButton.scopeMenu())
        let item = try #require(open.session.list.header.scopeButton.scopeMenu()?.items.first { $0.representedObject as? String == AppScene.secondAccount.rawValue })
        let switches = window.statistics.accountSwitches
        _ = NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item)
        await open.scene.settle { window.statistics.accountSwitches == switches + 1 }
        let second = open.session
        await open.scene.settle { second.ownName == UserText("Noor") }
        let afterSwitch = describe(second.list.header.scopeButton.scopeMenu())
        let tile = describe(window.accountMenu())
        await open.close()

        // Assert
        #expect(atLaunch == ["\(user)|on", "\(user)|off", "-", "Add Account…|off", "Settings…|off"])
        #expect(afterSwitch == ["\(user)|off", "Noor|on", "-", "Add Account…|off", "Settings…|off"])
        #expect(afterSwitch == tile)
    }

    /// A locked account's window state swaps in and out with the account tile's switch ([S20], CR-W14-25): choosing the
    /// locked account shows its locked state at once, the search field, Back and Forward, the tabs and + disabled while
    /// the account tile still switches; choosing the first account again shows its list and conversation, all enabled.
    /// The window never showed the locked account unlocked. The second account's owner start is refused as locked (its
    /// own rollback marker's path), so nothing lifts its lock while the test runs.
    @Test func lockedAccountWindowStateSwapsListAndTranscript() async throws {
        // Arrange
        let open = try await Self.launch { scene, second in
            let agent = try await AccountRegistry.open(scene.paths, writer: .agent, profile: .host, signals: LocalOnlySignals())
            try await agent.storeLock(AccountLock(reason: UserText("Locked while you were away")), for: second.key)
            let marker = AppScene.rollbackMarkerPrefix + second.deviceId.rawValue
            for method in [HTTPMethod.get, .put] {
                scene.transport.answer(method, pathPrefix: marker, status: 401, body: AccountRestrictionCompositionTests.lockedBody)
            }
        }
        let window = open.window
        let rail = window.shell.rail
        try await open.showHeader(of: open.rooms[0])

        // Act
        try await Self.choose(AppScene.secondAccount, in: open)
        let locked = (
            window.lockedSlots.state, window.toolbar.search.searchField.isEnabled, rail.tabTiles.map { $0.isEnabled }, rail.createTile.isEnabled,
            rail.accountTile.isEnabled, window.canPerform(.newMessage)
        )
        try await Self.choose(open.account.key, in: open)
        await open.scene.settle { window.header.content?.conversation == open.rooms[0].rawValue }
        let active = (
            window.lockedSlots.state, window.toolbar.search.searchField.isEnabled, rail.tabTiles.map { $0.isEnabled }, rail.createTile.isEnabled,
            window.canPerform(.newMessage)
        )
        let shown = window.statistics.lockStatesShown
        let stillLocked = Self.isLocked(open.composition.process?.restrictions.restriction(of: AppScene.secondAccount))
        await open.close()

        // Assert
        #expect(stillLocked)
        #expect(locked.0 == LockedAccountState.locked)
        #expect(locked.1 == false)
        #expect(locked.2.allSatisfy { !$0 })
        #expect(locked.3 == false)
        #expect(locked.4)
        #expect(locked.5 == false)
        #expect(active.0 == LockedAccountState.active)
        #expect(active.1)
        #expect(active.2.allSatisfy { $0 })
        #expect(active.3)
        #expect(active.4)
        #expect(shown == [LockedAccountState.active, .locked, .active])
    }

    /// A relaunch while the registry holds a lock draws the locked state from the first frame (3.3.5): the window's first
    /// lock state is `locked`, never an unlocked list first, and its shell actions are disabled. The server keeps refusing
    /// the account as locked, so nothing lifts the lock while the test reads.
    @Test func firstFrameAfterARelaunchIsAlreadyLocked() async throws {
        // Arrange
        let clock = ManualTimeSource()

        // Act
        let open = try await OpenWindow.launch(rooms: 1, time: clock, syncJitter: .none) { scene, account in
            let agent = try await AccountRegistry.open(scene.paths, writer: .agent, profile: .host, signals: LocalOnlySignals())
            try await agent.storeLock(AccountLock(reason: UserText("Locked while you were away")), for: account.key)
            scene.transport.answer(.get, AccountRestrictionCompositionTests.syncPath, status: 401, body: AccountRestrictionCompositionTests.lockedBody)
            AccountRestrictionCompositionTests.refuseTheOwnersStartAsLocked(on: scene.transport)
        }
        let window = open.window
        let shown = window.statistics.lockStatesShown
        let field = window.toolbar.search.searchField.isEnabled
        let tabs = window.shell.rail.tabTiles.map { $0.isEnabled }
        let stillLocked = Self.isLocked(open.composition.process?.restrictions.restriction(of: open.account.key))
        await open.close()

        // Assert
        #expect(stillLocked)
        #expect(shown == [LockedAccountState.locked])
        #expect(field == false)
        #expect(tabs.allSatisfy { !$0 })
    }

    /// A store that cannot open shows its full page ([S31], 3.3.5): no account session, the toolbar hidden, the list
    /// pane collapsed so the one card starts after the rail, the page's symbol, headline, sentence and Open Storage
    /// Settings… in the card, and only the account tile on the rail.
    @Test func storeCannotOpenShowsTheFullPage() async throws {
        // Arrange
        let scene = try AppScene(time: nil, syncJitter: .none)
        let account = try await scene.signIn()
        try Data(repeating: 0x5A, count: 8_192).write(to: StoreLocation(root: scene.paths, account: account.key).paths.store)
        let composition = scene.composition()

        // Act
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let window = try #require(composition.window)
        let page = window.storePage
        let rail = window.shell.rail
        let reading = (
            window.session == nil, Self.isHidden(window.toolbar.state), window.split.listItem.isCollapsed, window.split.isRightCardShown,
            rail.accountTile.isHidden, (rail.tabTiles + [rail.createTile, rail.profileTile]).allSatisfy(\.isHidden)
        )
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(reading.0)
        #expect(reading.1)
        #expect(reading.2)
        #expect(reading.3 == false)
        #expect(reading.4 == false)
        #expect(reading.5)
        #expect(page?.kind == .storeUnavailable)
        #expect(page?.headlineLabel.stringValue == "Fabric Can't Read This Account")
        #expect(page?.sentenceLabels.map(\.stringValue) == [AppCopy.storeUnavailable])
        #expect(page?.primary?.title == AppCopy.openStorageSettings)
    }
}

extension WindowAccountSwitchTests {
    /// Whether `fact` is a lock.
    static func isLocked(_ fact: RestrictionFact?) -> Bool {
        if case .restricted(.locked, _) = fact {
            return true
        }
        return false
    }

    /// Whether the toolbar is hidden.
    static func isHidden(_ state: ToolbarState) -> Bool {
        if case .hidden = state {
            return true
        }
        return false
    }
}

extension AppScene {
    /// The second account's key (`signInSecondAccount`).
    static let secondAccount = try! AccountKey("5ce9e5ce9e5ce9e5ce9e5ce9e5ce9e02")
}
