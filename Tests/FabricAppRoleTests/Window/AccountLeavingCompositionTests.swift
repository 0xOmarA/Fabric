import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCallMedia
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricVoIP
import Foundation
import ScreenCaptureKit
import Testing

/// What still reached an account after it left, through the production composition (DESIGN.md 3.19): the composers'
/// suggestions, a call placed from a picker that was up or whose room reads ended after the departure, open menus (the
/// Settings window's and the Dock's too), registry reads that end out of order or fail, the Dock, the session's own
/// followers, the search field's recents, the thread card's draft and Settings' Sign Out… of an account the window does
/// not list. The oracles are the composers' popups, the scripted engine's capture plans and media, the call registry,
/// the menus' tracking, the window's rows and scopes, the Dock's accounts and badge, the session's running followers,
/// the search panel's content, the stored draft and the prompts.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountLeavingCompositionTests {
    /// The thread's root in the first room, Alice's.
    nonisolated static let root = ThreadComposerCompositionTests.root

    /// Launches the first account over one room holding Alice (named "Alice") and her thread, and the second account
    /// with `WindowAccountSwitchTests.others`.
    static func launchWithThread() async throws -> OpenWindow {
        let room = try RoomId("!room0:fabric.test")
        return try await OpenWindow.launch(rooms: 1, extra: ThreadComposerCompositionTests.thread(in: room)) { scene, account in
            try await scene.name(AppScene.alice, "Alice", in: room, of: account.key)
            let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ThreadOrder.appendLive([ThreadLiveReply(event: ThreadComposerCompositionTests.reply, root: root)], batch: batch, in: &txn)
            }
            let second = try await scene.signInSecondAccount()
            try await scene.join(
                WindowAccountSwitchTests.others.enumerated().map { SceneRoom(room: $0.element, name: "Other \($0.offset)") }, in: second.key)
        }
    }

    /// Retires `account` in the registry the app holds, which signals the change.
    static func retire(_ account: AccountKey, in open: OpenWindow) async throws {
        let registry = try #require(open.composition.process?.registry)
        let row = try #require(try await registry.accounts().first { $0.key == account })
        _ = try await registry.transition(account, from: row.sequence, to: .retired(.sealingKeyLost))
    }

    /// Retires `account` in a registry of its own that signals nothing, so the app hears of it only when it reads the
    /// registry for another reason.
    static func retireQuietly(_ account: AccountKey, in open: OpenWindow) async throws {
        let registry = try await AccountRegistry.open(open.scene.paths, writer: .app, profile: .host, signals: LocalOnlySignals())
        let row = try #require(try await registry.accounts().first { $0.key == account })
        _ = try await registry.transition(account, from: row.sequence, to: .retired(.sealingKeyLost))
        await registry.close()
    }

    /// The titles of `menu`'s items and of its submenus' items, at any depth.
    static func titles(_ menu: NSMenu) -> [String] {
        menu.items.flatMap { item in [item.title] + (item.submenu.map(titles) ?? []) }
    }

    /// Makes the composition's next registry read after a change fail, and settles until it did.
    static func failTheNextAccountsRead(in open: OpenWindow) async throws {
        let paths = open.scene.paths
        let reads = open.composition.unreadableRegistryReads
        open.composition.accountsReading = {
            try? UnreadableRegistry.make(under: paths)
        }
        let process = try #require(open.composition.process)
        process.signals.post(.accountsChanged)
        await open.scene.settle { open.composition.unreadableRegistryReads > reads }
        open.composition.accountsReading = {}
        try UnreadableRegistry.restore(under: paths)
    }

    /// The pictures the first account's window kept (R15) go when that account is removed and the window shows the second
    /// account: nothing but the account's session holds them.
    @Test func theKeptPicturesGoWhenTheAccountLeaves() async throws {
        // Arrange
        let open = try await Self.launchWithThread()
        let window = open.window
        try await open.showRoomWithRows(open.rooms[0])
        // No proposed rect: the image's own size.
        let decoded = unsafe NSImage(data: MediaCompositionTests.png)?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let picture = try #require(decoded)
        open.session.keptPictures.keep(picture, for: try MxcUri("mxc://fabric.test/alice-face"))
        weak let kept = open.session.keptPictures
        let keptBefore = kept?.count

        // Act
        try await Self.retire(open.account.key, in: open)
        await open.scene.settle { window.session?.surface.key == AppScene.secondAccount }
        _ = await open.scene.rest()
        let freed = kept == nil
        await open.close()

        // Assert
        #expect(keptBefore == 1)
        #expect(freed, "the departed account's kept pictures outlived its session")
    }

    /// Alice's suggestion is up in the shown room's composer and in the thread card's when the first account is removed:
    /// both popups go, the thread card's included, which the shown room's composer does not hold.
    @Test func everyComposersSuggestionsGoWhenTheAccountLeaves() async throws {
        // Arrange
        let open = try await Self.launchWithThread()
        let window = open.window
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)
        window.openThread(Self.root, in: TimelineKey(account: open.account.key, room: room, thread: .main))
        await open.scene.settle { window.threadCard.composer != nil }
        let main = try await MentionSuggestionCompositionTests.type("@Ali", in: open)
        let thread = try #require(window.threadCard.composer)
        thread.textView.insertText("@Ali", replacementRange: NSRange(location: NSNotFound, length: 0))
        await open.scene.settled { await thread.autocompleteSettled() }
        let before = (main.popupVisibility, thread.popupVisibility, thread.suggestions.map(\.title))
        let first = open.session

        // Act
        try await Self.retire(open.account.key, in: open)
        await open.scene.settle { window.signedInAccounts.map(\.key) == [AppScene.secondAccount] }
        let after = (main.popupVisibility, thread.popupVisibility, first.ui.isLive)
        await open.scene.settle { window.session?.surface.key == AppScene.secondAccount }
        await open.close()

        // Assert
        #expect(before.0 == .visible)
        #expect(before.1 == .visible)
        #expect(before.2 == ["Alice"])
        #expect(after.0 == .hidden)
        #expect(after.1 == .hidden)
        #expect(after.2 == false)
    }

    /// Share My Screen…'s picker is still up when the shown account is removed: once the user picks a window, no call is
    /// placed, nothing is captured and nothing is said, and the account's calls refuse any later call.
    @Test func aScreenShareWhosePickerWasUpWhenTheAccountLeftPlacesNoCall() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        let room = open.rooms[0]
        let first = open.session
        let picker = open.scene.callMedia.picker
        let engine = open.scene.callMedia.engine
        let prompts = open.scene.prompts
        first.open(room, origin: .keyboard)
        await open.scene.settle { window.canPerform(.shareMyScreen) }
        let gate = HeldGate()
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        picker.gate = gate
        picker.choice = "window-1"
        window.perform(.shareMyScreen)
        await open.scene.settle { gate.waiting == 1 }

        // Act
        try await Self.retire(open.account.key, in: open)
        await open.scene.settle { window.session?.surface.key == AppScene.secondAccount }
        gate.release()
        await open.commandsSettled()
        await open.scene.settle(untilAsync: { await first.calls.registry.sessions().isEmpty })
        let late = await open.scene.settled { await first.calls.start(.voice, in: room) }
        let after = (engine.plans, first.calls.live.isEmpty, first.calls.isClosed, prompts.informations, prompts.confirmations.count, picker.shown)
        await open.close()

        // Assert
        #expect(after.0.isEmpty)
        #expect(after.1)
        #expect(after.2)
        #expect(after.3.isEmpty)
        #expect(after.4 == 0)
        #expect(after.5 == 1)
        #expect(late == .accountLeft)
    }

    /// A context menu and the account tile's menu are open when the shown account is removed: both end their tracking,
    /// and the account tile's menu, which names the second account too, is registered with its scope until it ended; a
    /// menu of the menu bar names no account and is registered with none.
    @Test func theOpenMenusOfADepartedAccountEndTheirTracking() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        let first = open.session
        let second = window.accountScope(of: AppScene.secondAccount)
        let context = TrackedMenu(center: open.scene.menuTracking)
        let accounts = TrackedMenu(center: open.scene.menuTracking)
        accounts.identifier = NSUserInterfaceItemIdentifier("fabric.accountMenu")
        let bar = TrackedMenu(center: open.scene.menuTracking)
        let barItem = NSMenuItem(title: "Test", action: nil, keyEquivalent: "")
        barItem.submenu = bar
        window.menuBar.menu.addItem(barItem)
        let menusBefore = (first.ui.presented.filter { $0 == .menu }.count, second.presented.filter { $0 == .menu }.count)

        // Act
        for menu in [context, accounts, bar] {
            open.scene.menuTracking.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        }
        let open1 = (first.ui.presented.filter { $0 == .menu }.count, second.presented.filter { $0 == .menu }.count)
        try await Self.retire(open.account.key, in: open)
        await open.scene.settle { window.signedInAccounts.map(\.key) == [AppScene.secondAccount] }
        let after = (context.cancels, accounts.cancels, second.presented.filter { $0 == .menu }.count, second.isLive)
        window.menuBar.menu.removeItem(barItem)
        await open.scene.settle { window.session?.surface.key == AppScene.secondAccount }
        await open.close()

        // Assert
        #expect(menusBefore.0 == 0)
        #expect(menusBefore.1 == 0)
        #expect(open1.0 == 2)
        #expect(open1.1 == 1)
        #expect(after.0 >= 1)
        #expect(after.1 >= 1)
        #expect(after.2 == 0)
        #expect(after.3)
    }

    /// The Settings window shows the second account's pane while the main window shows the first account, and a pop-up
    /// menu opens in the Settings window: it is registered with the second account's scope only, so the first account's
    /// removal leaves it open, and the second account's removal ends its tracking.
    @Test func aSettingsMenuEndsWithTheAccountOfItsPaneOnly() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        let first = open.session
        window.openSettings(.account(AppScene.secondAccount, tab: .accountInformation))
        await open.scene.settle { window.settings?.window != nil }
        let settingsWindow = try #require(window.settings?.window)
        window.menuWindow = { _ in settingsWindow }
        let second = window.accountScope(of: AppScene.secondAccount)
        let popUp = TrackedMenu(center: open.scene.menuTracking)

        // Act
        open.scene.menuTracking.post(name: NSMenu.didBeginTrackingNotification, object: popUp)
        let registered = (first.ui.presented.filter { $0 == .menu }.count, second.presented.filter { $0 == .menu }.count)
        try await Self.retire(open.account.key, in: open)
        await open.scene.settle { window.signedInAccounts.map(\.key) == [AppScene.secondAccount] }
        let afterTheFirstLeft = popUp.cancels
        try await Self.retire(AppScene.secondAccount, in: open)
        await open.scene.settle { window.signedInAccounts.isEmpty }
        let afterTheSecondLeft = popUp.cancels
        await open.close()

        // Assert
        #expect(registered.0 == 0)
        #expect(registered.1 == 1)
        #expect(afterTheFirstLeft == 0)
        #expect(afterTheSecondLeft >= 1)
    }

    /// Two compositions in one process, as the interface suite runs its tests side by side: a menu that begins tracking
    /// in one composition's window is registered with that composition's shown account only, so the other composition's
    /// account leaving (another test's departure, or its end) leaves it open. Heard on one center for the whole process,
    /// the other composition's window registered it with its own shown account too, and its departure ended it.
    @Test func aMenuOfOneCompositionStaysOpenWhenAnotherCompositionsAccountLeaves() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let other = try await OpenWindow.launch(rooms: 1)
        let menu = TrackedMenu(center: open.scene.menuTracking)

        // Act
        open.scene.menuTracking.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        let registered = (open.session.ui.presented.filter { $0 == .menu }.count, other.session.ui.presented.filter { $0 == .menu }.count)
        try await Self.retire(other.account.key, in: other)
        await other.scene.settle { other.window.signedInAccounts.isEmpty }
        let afterTheOtherLeft = menu.cancels
        await other.close()
        await open.close()

        // Assert
        #expect(registered.0 == 1)
        #expect(registered.1 == 0)
        #expect(afterTheOtherLeft == 0)
    }

    /// The lookup the window's `menuWindow` makes over the window of the event at hand and the key window
    /// (`menuWindow(eventWindow:keyWindow:)`): a pop-up clicked in the Settings window while the main window is key opened
    /// in the Settings window, so it is registered with the account of Settings' pane; a menu whose event names no window
    /// (one opened from the keyboard, or no event at all) opened in the key window; with neither, in no window. A lookup
    /// that preferred the key window would register a Settings pop-up with the main window's account, which the pane does
    /// not name. Neither window is shown or has a window device.
    @Test func theMenuWindowIsTheWindowOfTheEventElseTheKeyWindow() {
        // Arrange
        let settingsWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 640), styleMask: [.titled], backing: .buffered, defer: true)
        let mainWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800), styleMask: [.titled], backing: .buffered, defer: true)
        for window in [settingsWindow, mainWindow] {
            window.isReleasedWhenClosed = false
        }

        // Act
        let found = (
            MainWindowController.menuWindow(eventWindow: settingsWindow, keyWindow: mainWindow),
            MainWindowController.menuWindow(eventWindow: nil, keyWindow: mainWindow), MainWindowController.menuWindow(eventWindow: nil, keyWindow: nil)
        )

        // Assert
        #expect(found.0 === settingsWindow)
        #expect(found.1 === mainWindow)
        #expect(found.2 == nil)
    }

    /// The Dock menu, which names every signed-in account's conversations, is open while the first account is shown, and
    /// the second account is removed: its tracking ends. The menu the Dock builds carries the identifier that registers
    /// it with every signed-in account's scope.
    @Test func theDockMenuEndsWhenAnAccountItNamesLeaves() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        let dock = try #require(open.composition.dock)
        let second = window.accountScope(of: AppScene.secondAccount)
        let built = dock.menu().identifier
        let menu = TrackedMenu(center: open.scene.menuTracking)
        menu.identifier = DockMenuBuilder.menuIdentifier

        // Act
        open.scene.menuTracking.post(name: NSMenu.didBeginTrackingNotification, object: menu)
        let registered = (open.session.ui.presented.filter { $0 == .menu }.count, second.presented.filter { $0 == .menu }.count)
        try await Self.retire(AppScene.secondAccount, in: open)
        await open.scene.settle { window.signedInAccounts.map(\.key) == [open.account.key] }
        let after = menu.cancels
        await open.close()

        // Assert
        #expect(built == DockMenuBuilder.menuIdentifier)
        #expect(registered.0 == 1)
        #expect(registered.1 == 1)
        #expect(after >= 1)
    }

    /// A call's reads of its room have ended (the room's members and power levels for Start Voice Call and Share My
    /// Screen…, the stored invite for a notification's Answer) and are held when the shown account is removed: once they
    /// hand back, nothing is placed, captured, received or answered, and the call says the account left.
    @Test(arguments: DepartedCallStep.allCases)
    func aCallWhoseRoomReadsEndAfterTheAccountLeftDoesNothing(_ step: DepartedCallStep) async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let call = try CallID("stored-call")
        let open = try await OpenWindow.launch(
            rooms: 2, extra: [.callInvite("$invite:fabric.test", call: "stored-call", in: room, at: 1_700_000_100_000)]
        ) { scene, _ in
            let second = try await scene.signInSecondAccount()
            try await scene.join(
                WindowAccountSwitchTests.others.enumerated().map { SceneRoom(room: $0.element, name: "Other \($0.offset)") }, in: second.key)
        }
        let calls = open.session.calls
        let engine = open.scene.callMedia.engine
        let selection = calls.registerScreenContent(PickedScreenContent(SCContentFilter()))
        let gate = HeldGate()
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        calls.roomRead = { _ in
            await gate.pass()
        }
        let placing = open.scene.begin("test.departedCall") { () -> DepartedCallEnd in
            switch step {
            case .startCall: return .started(await calls.start(.voice, in: room))
            case .shareScreen: return .started(await calls.startScreenShare(selection, in: room))
            case .answerInvite:
                await calls.handle(.answer, call: call, in: room)
                return .handled
            }
        }
        await open.scene.settle { gate.waiting == 1 }

        // Act
        try await Self.retire(open.account.key, in: open)
        await open.scene.settle { calls.isClosed && open.window.session?.surface.key == AppScene.secondAccount }
        gate.release()
        let end = await open.scene.result(of: placing)
        await open.commandsSettled()
        let sessions = await calls.registry.sessions()
        let after = (engine.plans, engine.prepared, sessions.map(\.call.room))
        await open.close()

        // Assert
        #expect(end == step.end)
        #expect(after.0.isEmpty)
        #expect(after.1.isEmpty)
        #expect(after.2.isEmpty)
    }

    /// The first account's recents are being read for the toolbar's search field (Search All Rooms focused it) when the
    /// account is removed and the window sets the field up for the second account through its own search set-up: the
    /// first account's answer, which comes after, never reaches the panel, and the field focused again shows nothing
    /// until the second account's recents are read, and then only conversations of the second account.
    @Test func aRecentsReadHeldAcrossTheNextAccountsSearchSetUpShowsNothingOfTheFirst() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        let field = window.searchField
        let firstRoom = open.rooms[0]
        let gate = HeldGate()
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        let held = SearchConversation(room: firstRoom, name: "Room 0", mark: .publicRoom, line: .members(2), membership: .joined, encrypted: false)
        field.describer = HeldRecents(gate: gate, recents: [held])
        window.perform(.searchAllRooms)
        try #require(field.focused)
        await open.scene.settle { gate.waiting >= 1 }

        // Act
        try await Self.retire(open.account.key, in: open)
        await open.scene.settle { window.session?.surface.key == AppScene.secondAccount && field.describer is StoreSearchDescriber }
        gate.release()
        await open.scene.settled { await field.settled() }
        let afterTheAnswer = field.content
        window.window?.makeFirstResponder(nil)
        window.perform(.searchAllRooms)
        let onFocus = field.content
        await open.scene.settled { await field.settled() }
        let nextRecents = field.content
        await open.close()

        // Assert
        #expect(!Self.rooms(in: afterTheAnswer).contains(firstRoom))
        #expect(onFocus == .hidden)
        #expect(Set(Self.rooms(in: nextRecents)).isSubset(of: WindowAccountSwitchTests.others))
    }

    /// The conversations `content` lists.
    static func rooms(in content: SearchSuggestionsContent) -> [RoomId] {
        switch content {
        case .hidden: []
        case .recents(let recents, _, _): recents.map(\.room)
        case .typing(let rows):
            rows.compactMap { row in
                if case .conversation(let conversation) = row { conversation.room } else { nil }
            }
        }
    }

    /// A read of the registry that the app's activation started ends after the second account was removed and a newer
    /// read applied that: its rows, which still list the second account, are ignored, so the window lists only the first
    /// account and the second account has no live scope again.
    @Test func aRegistryReadThatEndsAfterANewerOneListsNoDepartedAccountAgain() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        try await Self.failTheNextAccountsRead(in: open)
        let gate = HeldGate()
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        let reads = ReadCount()
        open.composition.accountsRead = {
            reads.count += 1
            if reads.count == 1 {
                await gate.pass()
            }
        }
        let activation = open.scene.begin("test.activated") { await open.composition.activated() }
        await open.scene.settle { gate.waiting == 1 }

        // Act
        try await Self.retire(AppScene.secondAccount, in: open)
        await open.scene.settle { window.signedInAccounts.map(\.key) == [open.account.key] }
        gate.release()
        _ = await open.scene.result(of: activation)
        await open.commandsSettled()
        let after = (
            window.signedInAccounts.map(\.key), window.scopes.admits(AppScene.secondAccount), window.accountScope(of: AppScene.secondAccount).isLive,
            window.scopes.accounts, reads.count
        )
        await open.close()

        // Assert
        #expect(after.0 == [open.account.key])
        #expect(after.1 == false)
        #expect(after.2 == false)
        #expect(after.3 == [open.account.key])
        #expect(after.4 == 2)
    }

    /// The window shows the second account when it is removed, and the read that would see it leave fails: the window
    /// keeps it until the app's next activation, which reads the registry again, so its scope tears down and the window
    /// moves on to the first account.
    @Test func aDepartureMissedOnAnUnreadableReadIsFollowedAtTheNextActivation() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        window.navigate(to: .room(AppScene.secondAccount, .room(WindowAccountSwitchTests.others[0]), via: []))
        await open.scene.settle { window.session?.surface.key == AppScene.secondAccount }
        let second = try #require(window.session)
        let paths = open.scene.paths
        let reads = open.composition.unreadableRegistryReads
        open.composition.accountsReading = {
            try? UnreadableRegistry.make(under: paths)
        }

        // Act
        try await Self.retire(AppScene.secondAccount, in: open)
        await open.scene.settle { open.composition.unreadableRegistryReads > reads }
        open.composition.accountsReading = {}
        try UnreadableRegistry.restore(under: paths)
        let missed = (window.session === second, second.ui.isLive, window.signedInAccounts.count)
        await open.scene.settled { await open.composition.activated() }
        await open.scene.settle { window.session?.surface.key == open.account.key }
        let followed = (second.ui.isLive, window.signedInAccounts.map(\.key), window.openedSessions().map(\.surface.key))
        await open.close()

        // Assert
        #expect(missed.0)
        #expect(missed.1)
        #expect(missed.2 == 2)
        #expect(followed.0 == false)
        #expect(followed.1 == [open.account.key])
        #expect(followed.2 == [open.account.key])
    }

    /// The Dock lists the second account and counts its invite; the second account is removed while the Dock's own reads
    /// of the registry fail: once the composition reads the departure, the Dock lists only the first account, its badge
    /// counts nothing and its menu names no conversation of the second.
    @Test func theDockDropsADepartedAccountWhileItsOwnReadsFail() async throws {
        // Arrange
        let invited = try RoomId("!invited:fabric.test")
        let open = try await WindowAccountSwitchTests.launch { scene, second in
            try await scene.invite(to: invited, name: "Invited", in: second.key)
        }
        let dock = try #require(open.composition.dock)
        await open.scene.settle { dock.accounts.count == 2 && dock.badge == .count(1) }
        let secondName = try #require(dock.accounts.first { $0.key == AppScene.secondAccount }?.name)
        let menuBefore = Self.titles(dock.menu())
        let paths = open.scene.paths
        try await Self.failTheNextAccountsRead(in: open)
        try await Self.retireQuietly(AppScene.secondAccount, in: open)
        open.composition.accountsRead = {
            try? UnreadableRegistry.make(under: paths)
        }

        // Act
        await open.scene.settled { await open.composition.activated() }
        await open.scene.settle { open.window.signedInAccounts.map(\.key) == [open.account.key] }
        let reads = dock.reads
        dock.refresh()
        await open.scene.settle { dock.reads > reads }
        let menu = Self.titles(dock.menu())
        let after = (dock.accounts.map(\.key), dock.badge, dock.accountsReadable, menu)
        open.composition.accountsRead = {}
        try UnreadableRegistry.restore(under: paths)
        await open.close()

        // Assert
        #expect(menuBefore.contains(secondName))
        #expect(after.0 == [open.account.key])
        #expect(after.1 == BadgeValue.hidden)
        #expect(after.2 == false)
        #expect(!after.3.contains(secondName))
    }

    /// A read of the registry after a change has read it, and is held, when the second account signs in: the Dock's own
    /// read lists the second account; the held read then applies rows without it, which drops it from the Dock, and the
    /// read the sign-in's change asked for lists it again: the Dock lists it again, beside the first account.
    @Test func theDockListsAgainAnAccountAnOlderReadLeftOut() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let process = try #require(open.composition.process)
        let dock = try #require(open.composition.dock)
        await open.scene.settle { dock.accounts.map(\.key) == [open.account.key] }
        let older = HeldGate()
        let newer = HeldGate()
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        let reads = ReadCount()
        open.composition.accountsRead = {
            reads.count += 1
            await (reads.count == 1 ? older : newer).pass()
        }
        process.signals.post(.accountsChanged)
        await open.scene.settle { older.waiting == 1 }
        let second = try await open.scene.signInSecondAccount(registry: process.registry)
        await open.scene.settle { dock.accounts.count == 2 }
        let listed = dock.accounts.map(\.key)

        // Act
        older.release()
        await open.scene.settle { newer.waiting == 1 }
        let leftOut = dock.accounts.map(\.key)
        newer.release()
        await open.scene.settle { open.window.signedInAccounts.count == 2 }
        _ = await open.scene.rest()
        let after = dock.accounts.map(\.key)
        open.composition.accountsRead = {}
        await open.close()

        // Assert
        #expect(listed == [open.account.key, second.key])
        #expect(leftOut == [open.account.key])
        #expect(after == [open.account.key, second.key])
    }

    /// The shown account's session follows its verification flows, health, server notices, receipt choice, presence,
    /// own name and server facts; the account is removed while the test still holds the session: every one of them
    /// stops.
    @Test func theSessionsFollowersStopWhenItsAccountLeaves() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let first = open.session
        await open.scene.settle { first.showOnline != .notRead }
        let before = first.runningFollowers

        // Act
        try await Self.retire(open.account.key, in: open)
        await open.scene.settle { open.window.session?.surface.key == AppScene.secondAccount }
        await open.scene.settle { first.runningFollowers == 0 }
        let after = first.runningFollowers
        await open.close()

        // Assert
        #expect(before > 0)
        #expect(after == 0)
    }

    /// Text typed in the thread card's message box is kept when the card is closed at once, before its 2 s save: the
    /// thread opened again shows it.
    @Test func closingTheThreadCardKeepsTheDraftTypedJustBefore() async throws {
        // Arrange
        let threads = ThreadCardCompositionTests.self
        let open = try await threads.launch()
        let window = open.window
        try await threads.openFromRepliesBar(open)
        let draft = "Meet at the station"
        try #require(window.threadCard.composer).textView.insertText(draft, replacementRange: NSRange(location: NSNotFound, length: 0))

        // Act
        window.threadCard.onClose()
        await open.commandsSettled()
        let closed = threads.cardIsGone(open)
        try await threads.openFromRepliesBar(open)
        await open.scene.settle { window.threadCard.composer?.textView.string == draft }
        let reopened = window.threadCard.composer?.textView.string
        await open.close()

        // Assert
        #expect(closed)
        #expect(reopened == draft)
    }

    /// Settings' Sign Out… of an account the window does not list as signed in reads the registry first: an account it
    /// lists is asked about; one it does not list is said to be not signed in, and while the registry cannot be read the
    /// window says that the accounts cannot be read, so the click is never ignored.
    @Test func signOutOfAnAccountTheWindowDoesNotListReadsTheRegistryOrSaysWhy() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let window = open.window
        let prompts = open.scene.prompts
        prompts.confirmation = .cancelled
        let secondRow = try #require(window.signedInAccounts.first { $0.key == AppScene.secondAccount })
        window.signedInAccounts = window.signedInAccounts.filter { $0.key != AppScene.secondAccount }
        let unlisted = window.accountScope(of: AppScene.secondAccount).isLive

        // Act
        window.askToLeave(AppScene.secondAccount, guest: false)
        await open.commandsSettled()
        let listed = (prompts.confirmations, window.signedInAccounts.map(\.key))
        try await Self.retire(AppScene.secondAccount, in: open)
        await open.scene.settle { window.signedInAccounts.map(\.key) == [open.account.key] }
        window.askToLeave(AppScene.secondAccount, guest: false)
        await open.commandsSettled()
        try UnreadableRegistry.make(under: open.scene.paths)
        window.askToLeave(AppScene.secondAccount, guest: false)
        await open.commandsSettled()
        try UnreadableRegistry.restore(under: open.scene.paths)
        let said = (prompts.informations, prompts.confirmations.count, window.statistics.departureListingReads)
        await open.close()

        // Assert
        #expect(unlisted == false)
        #expect(listed.0 == [AppCopy.signOutQuestion(secondRow.userId.rawValue, risk: nil, unsent: .unreadable)])
        #expect(listed.1 == [open.account.key, AppScene.secondAccount])
        #expect(said.0 == [AppCopy.accountNotSignedIn, AppCopy.accountsUnreadable])
        #expect(said.1 == 1)
        #expect(said.2 == 3)
    }
}

/// A menu whose tracking a test says began, recording each time it is asked to end its tracking and posting that it
/// ended, as AppKit does.
private final class TrackedMenu: NSMenu {
    /// How many times its tracking was asked to end.
    private(set) var cancels = 0
    /// Where its scene's window hears of menu tracking.
    private let center: NotificationCenter

    /// A menu whose tracking is told to `center`.
    init(center: NotificationCenter) {
        self.center = center
        super.init(title: "")
    }

    /// Menus are built in code only.
    required init(coder: NSCoder) {
        center = .default
        super.init(coder: coder)
    }

    /// Records the end of its tracking and posts it.
    override func cancelTracking() {
        cancels += 1
        center.post(name: NSMenu.didEndTrackingNotification, object: self)
    }
}

/// What a departed account's call was doing when the account left.
enum DepartedCallStep: Sendable, CaseIterable {
    /// Start Voice Call.
    case startCall
    /// Share My Screen… before any call.
    case shareScreen
    /// A notification's Answer of an invite the store holds.
    case answerInvite

    /// How the call's step ends once the account left.
    var end: DepartedCallEnd {
        switch self {
        case .startCall, .shareScreen: .started(.accountLeft)
        case .answerInvite: .handled
        }
    }
}

/// How a departed account's call step ended.
enum DepartedCallEnd: Sendable, Equatable {
    /// A call start returned this.
    case started(CallStartOutcome)
    /// A notification's action returned.
    case handled
}

/// The first account's search describer as a test holds it: its recents wait at `gate`, then answer `recents`; it lists
/// and matches nothing.
private struct HeldRecents: SearchResultsDescribing {
    /// Where the recents wait.
    let gate: HeldGate
    /// What the recents answer.
    let recents: [SearchConversation]

    /// No listing.
    @concurrent func listing(of hits: [SearchHit], sources: [EventId: SearchResultSource], query: String, scope: SearchScopeChoice, now: Date) async
        -> SearchListing
    {
        .empty
    }

    /// No matches.
    @concurrent func conversations(matching text: String) async -> [SearchConversation] {
        []
    }

    /// `recents`, once the gate lets the read through.
    @concurrent func conversations(of rooms: [RoomId]) async -> [SearchConversation] {
        await gate.pass()
        return recents
    }
}

/// How many registry reads reached the test's hook.
@MainActor
private final class ReadCount {
    /// The count.
    var count = 0
}
