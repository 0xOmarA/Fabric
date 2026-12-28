import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricNet
import FabricPresentation
import FabricRuntime
import FabricSQLite
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestStore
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
    static func launch(
        secondToken: AccessToken = AppScene.accessToken, prepare: @escaping (AppScene, RegisteredAccount) async throws -> Void = { _, _ in }
    ) async throws -> OpenWindow {
        try await OpenWindow.launch(rooms: 2) { scene, _ in
            let second = try await scene.signInSecondAccount(token: secondToken)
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

    /// View uses the rail's actual account choices and switches through the same native action.
    @Test func accountSubmenuSwitchesAsTheTileMenuDoes() async throws {
        let open = try await Self.launch()
        let window = open.window
        let bar = window.menuBar
        let view = try #require(bar.menu(.view))
        let second = AppScene.secondAccount
        let rail = window.accountMenu().items.compactMap { $0.representedObject as? String }

        bar.menuNeedsUpdate(view)
        let menu = try #require(view.items.first { $0.identifier == FabricMenuBar.accountsIdentifier }?.submenu)
        let choices = menu.items.compactMap { $0.representedObject as? String }
        let item = try #require(menu.items.first { $0.representedObject as? String == second.rawValue })
        let sent = NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item)
        await open.scene.settle { window.session?.surface.key == second }
        bar.menuNeedsUpdate(view)
        let updated = view.items.first { $0.identifier == FabricMenuBar.accountsIdentifier }?.submenu
        let checked = updated?.items.first { $0.state == .on }?.representedObject as? String
        await open.close()

        #expect(choices.count == 2 && choices == rail)
        #expect(sent && checked == second.rawValue)
    }

    /// Switching through the account tile's menu brings back each account's list view and conversation, with its own
    /// Back and Forward: the second account starts with nothing shown and no history; back in the first, its
    /// conversation, its DMs view and its history are as it left them, Back walks only its own conversations, and Find in
    /// Conversation's scope did not follow the switch; back in the second, the conversation Back left it on, with Forward
    /// still offered.
    @Test func switchingAccountsRestoresEachAccountsScopeViewAndConversation() async throws {
        let open = try await Self.launch()
        let window = open.window
        let first = open.account.key
        let second = AppScene.secondAccount
        let awayRoom = try #require(open.rooms.first)
        let originalRoom = try #require(open.rooms.last)
        let otherFirst = try #require(Self.others.first)
        let otherLast = try #require(Self.others.last)
        try await open.showHeader(of: awayRoom)
        try await open.showHeader(of: originalRoom)
        open.session.chooseFilter(.people)
        window.header.find.performClick(nil)
        let field = window.searchField
        let scopedInFirst = (shown: field.field.stringValue, rooms: SearchFilterText(field.driver.reading.text).values(of: .in))

        try await Self.choose(second, in: open)
        let inSecond = (window.session?.surface.key, open.session.shownRoom, field.field.stringValue, window.canPerform(.back))
        try await open.showHeader(of: otherFirst)
        try await open.showHeader(of: otherLast)
        window.router.perform(.goBack, sender: nil)
        try await open.showHeader(of: otherFirst)
        try await Self.choose(first, in: open)
        await open.scene.settle { window.shownFacts?.room == originalRoom }
        let backInFirst = (
            open.session.shownRoom, open.session.listModel.filter, window.canPerform(.back), window.canPerform(.forward), field.field.stringValue
        )
        window.router.perform(.goBack, sender: nil)
        try await open.showHeader(of: awayRoom)
        let afterBack = (window.session?.surface.key, open.session.shownRoom)
        try await Self.choose(second, in: open)
        await open.scene.settle { window.shownFacts?.room == otherFirst }
        let backInSecond = (open.session.shownRoom, window.canPerform(.back), window.canPerform(.forward))
        await open.close()

        #expect(scopedInFirst.shown.hasPrefix("in:"))
        #expect(scopedInFirst.rooms == [originalRoom.rawValue])
        #expect(inSecond.0 == second)
        #expect(inSecond.1 == nil)
        #expect(inSecond.2.isEmpty)
        #expect(inSecond.3 == false)
        #expect(backInFirst.0 == originalRoom)
        #expect(backInFirst.1 == .people)
        #expect(backInFirst.2 && !backInFirst.3)
        #expect(backInFirst.4.isEmpty)
        #expect(afterBack.0 == first)
        #expect(afterBack.1 == awayRoom)
        #expect(backInSecond.0 == otherFirst)
        #expect(!backInSecond.1 && backInSecond.2)
        #expect(window.statistics.accountSwitches == 3)
    }

    /// Switching saves the draft under its own account's key before the editor is detached.
    /// Revisiting that account restores the exact selection as well as the text.
    @Test func aDraftSavedOnSwitchComesBackInItsOwnAccount() async throws {
        let open = try await Self.launch()
        let window = open.window
        let first = open.account.key
        let second = AppScene.secondAccount
        let process = try #require(open.composition.process)
        let custodian = process.environment.custodian
        let drafts = DraftStore(database: process.uiState.database, keys: DraftSealingKeys { custodian.sealingKey(for: $0) })
        let key = TimelineKey(account: first, room: open.rooms[0], thread: .main)
        window.navigate(to: .room(second, .room(Self.others[0]), via: []))
        await open.scene.settle { window.session?.surface.key == second && window.shownFacts?.room == Self.others[0] }
        try await Self.choose(first, in: open)
        await open.openRoom(open.rooms[0])
        _ = await open.scene.rest()
        let composer = try #require(window.pane.composer)
        composer.textView.insertText("typed before the switch", replacementRange: NSRange(location: NSNotFound, length: 0))
        let selection = NSRange(location: 6, length: 6)
        composer.textView.setSelectedRange(selection)

        try await Self.choose(second, in: open)
        _ = await open.scene.rest()
        let committed = try await drafts.draft(for: key).read
        await open.scene.time.advance(by: .seconds(2))
        _ = await open.scene.rest()
        try await Self.choose(first, in: open)
        _ = await open.scene.rest()
        let restored = (window.session?.shownRoom, window.pane.composer?.textView.string)
        let restoredSelection = window.pane.composer?.textView.selectedRange()
        await open.close()

        #expect(committed == .saved(composer.textView.document))
        #expect(restored.0 == open.rooms[0])
        #expect(restored.1 == "typed before the switch")
        #expect(restoredSelection == selection)
    }

    /// The account tile's menu titles each account by its display name with its user ID as the subtitle, and an account
    /// whose display name is not known by its user ID alone, so no item names the user ID twice; the window's account
    /// is checked, under the server's head and Preferences, and Add account… and Sign out… follow it. The profile both
    /// accounts share names the user "Noor Haddad"; the second account, not opened before the switch, has no name known
    /// until it is.
    @Test func accountMenuTitlesEachAccountByItsDisplayName() async throws {
        let open = try await Self.launch { scene, _ in
            scene.transport.answer(.get, Self.profilePath, status: 200, body: #"{"displayname":"Noor Haddad"}"#)
        }
        let window = open.window
        let user = AppScene.me.rawValue
        let first = open.session
        await open.scene.settle { first.ownName != nil }

        let atLaunch = window.accountMenu()
        try await Self.choose(AppScene.secondAccount, in: open)
        let second = open.session
        await open.scene.settle { second.ownName == UserText("Noor Haddad") }
        let afterSwitch = window.accountMenu()
        await open.close()

        func describe(_ menu: NSMenu) -> [String] {
            menu.items.map { $0.isSeparatorItem ? "-" : "\($0.title)|\($0.subtitle ?? "")|\($0.state == .on ? "on" : "off")" }
        }
        #expect(describe(atLaunch).prefix(4).map { String($0.split(separator: "|").first ?? "") } == ["fabric.test", "-", "Preferences", "-"])
        #expect(Array(describe(atLaunch).dropFirst(4)) == ["Noor Haddad|\(user)|on", "\(user)||off", "Add account…||off", "Sign out…||off"])
        #expect(Array(describe(afterSwitch).dropFirst(4)) == ["Noor Haddad|\(user)|off", "Noor Haddad|\(user)|on", "Add account…||off", "Sign out…||off"])
        #expect(MainWindowController.accountSubtitle(user: user, named: true, guest: true) == "\u{2068}\(user)\u{2069} · Guest")
        #expect(MainWindowController.accountSubtitle(user: user, named: false, guest: true) == "Guest")
    }

    /// Another account chosen in the account menu whose session takes longer than the loading delay to open covers the
    /// sidebar and the conversation with their skeletons, each pane's content hidden, so nothing of the account being
    /// left can be pressed meanwhile (C-134: nothing showed until the opener answered); nothing covers them before the
    /// delay, and the cover goes once the account opens.
    @Test func aSlowAccountOpeningCoversThePanesUntilItOpens() async throws {
        let open = try await Self.launch()
        let window = open.window
        try await open.showHeader(of: open.rooms[0])
        let held = Self.holdFirstOpening(of: window)
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        let item = try #require(window.accountMenu().items.first { $0.representedObject as? String == AppScene.secondAccount.rawValue })
        func covered() -> Bool {
            window.sidebar.body.isHidden && window.pane.body.isHidden
                && window.sidebar.view.subviews.contains { $0 is SkeletonView } && window.pane.view.subviews.contains { $0 is SkeletonView }
        }

        _ = NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item)
        await open.scene.settle { held.gate.waiting == 1 }
        let beforeTheDelay = covered()
        await open.scene.time.advance(by: MotionToken.loadingDelay.duration)
        let afterTheDelay = covered()
        held.gate.release()
        await open.scene.settle { held.firstLanded && window.session?.surface.key == AppScene.secondAccount }
        _ = await open.scene.rest()
        let afterOpening = (covered(), window.sidebar.body.isHidden, window.pane.body.isHidden)
        await open.close()

        #expect(!beforeTheDelay)
        #expect(afterTheDelay)
        #expect(!afterOpening.0 && !afterOpening.1 && !afterOpening.2)
    }

    /// A destination in another account (a notification's click, a link) switches the window to that account and shows
    /// the conversation it names, with no conversation of the first account left on screen (3.19).
    @Test func destinationInAnotherAccountSwitchesTheWindow() async throws {
        let open = try await Self.launch()
        let window = open.window
        try await open.showHeader(of: open.rooms[0])

        window.navigate(to: .room(AppScene.secondAccount, .room(Self.others[1]), via: []))
        await open.scene.settle { window.shownFacts?.room == Self.others[1] }
        let shown = (window.session?.surface.key, window.session?.shownRoom)
        await open.close()

        #expect(shown.0 == AppScene.secondAccount)
        #expect(shown.1 == Self.others[1])
    }

    /// A failed notification open should only explain itself if it is still the requested destination.
    @Test(arguments: [false, true]) func onlyTheCurrentDestinationCanShowAnOpeningError(movedOn: Bool) async throws {
        let open = try await Self.launch()
        let window = open.window
        try await open.showHeader(of: open.rooms[0])
        let gate = HeldGate()
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        window.openAccount = { _ in
            await gate.pass()
            return .accountsUnreadable
        }
        window.navigate(to: .room(AppScene.secondAccount, .room(Self.others[1]), via: []))
        await open.scene.settle { gate.waiting == 1 }

        if movedOn { try await open.showHeader(of: open.rooms[1]) }
        gate.release()
        await open.commandsSettled()
        let shown = window.session?.shownRoom
        let prompts = open.scene.prompts.informations
        await open.close()

        #expect(shown == open.rooms[movedOn ? 1 : 0])
        #expect(prompts == (movedOn ? [] : [AppCopy.accountsUnreadable]))
        #expect(window.statistics.unreadableAccountRefusals == (movedOn ? 0 : 1))
    }

    /// Holds the first opening of another account's session the window asks for, as a busy Mac would.
    static func holdFirstOpening(of window: MainWindowController) -> HeldFirstPass {
        let held = HeldFirstPass()
        let opener = window.openAccount
        window.openAccount = { account in
            await held.pass()
            return await opener(account)
        }
        return held
    }

    /// The old composer stays visible during the registry read. It must never receive the
    /// next account's typing or send a draft in response to Return during that read.
    @Test(arguments: [false, true])
    func accountSwitchGuardsTheOutgoingDraft(hasDestination: Bool) async throws {
        let open = try await Self.launch()
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        if hasDestination {
            try await Self.choose(AppScene.secondAccount, in: open)
            try await open.showHeader(of: Self.others[0])
            let destination = try #require(controller.pane.composer)
            destination.textView.insertText("keep this", replacementRange: NSRange(location: 0, length: 0))
            destination.textView.setSelectedRange(NSRange(location: 5, length: 4))
            try await Self.choose(open.account.key, in: open)
        }
        try await open.showHeader(of: open.rooms[0])
        _ = await open.scene.rest()
        let leaving = try #require(controller.pane.composer)
        leaving.textView.insertText("private draft", replacementRange: NSRange(location: 0, length: 0))
        try #require(window.makeFirstResponder(leaving.textView))
        let gate = Self.holdFirstOpening(of: controller)
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        let selection = try #require(controller.accountMenu().items.first { $0.representedObject as? String == AppScene.secondAccount.rawValue })
        _ = NSApplication.shared.sendAction(try #require(selection.action), to: selection.target, from: selection)
        window.sendEvent(try ComposerFocusRealWindowTests.key("\r", window, code: 36))
        await open.scene.settle { gate.gate.waiting == 1 }
        window.sendEvent(try ComposerFocusRealWindowTests.key("z", window, code: 6))
        window.sendEvent(try ComposerFocusRealWindowTests.key("\r", window, modifiers: .shift, code: 36))
        window.sendEvent(try ComposerFocusRealWindowTests.key("b", window, code: 11))
        window.sendEvent(try ComposerFocusRealWindowTests.key("\r", window, code: 36))
        let preserved = leaving.textView.string
        gate.gate.release()
        await open.scene.settle { controller.session?.surface.key == AppScene.secondAccount }
        _ = await open.scene.rest()
        let incoming = controller.pane.composer
        let result = incoming?.textView.string
        let focused = window.firstResponder === incoming?.textView
        await open.close()
        #expect(preserved == "private draft")
        #expect(result == (hasDestination ? "keep z\nb" : nil))
        if hasDestination { #expect(focused) }
    }

    /// Both accounts belong to the same room. The room ID alone cannot identify which draft should receive the key.
    @Test func switchingBackRestoresThreadTypingWithoutEditingEitherRoomDraft() async throws {
        let open = try await ThreadCardCompositionTests.launch(replies: 2, secondAccount: true)
        let controller = open.window
        let window = try #require(controller.window as? ShellWindow)
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        await open.scene.settle { controller.threadCard.timeline.readingPlace() != nil && controller.threadCard.composer?.draftRestored == true }
        let reply = try #require(controller.threadCard.composer)
        controller.pane.composer?.textView.insertText("main", replacementRange: NSRange(location: 0, length: 0))
        reply.textView.insertText("ac", replacementRange: NSRange(location: 0, length: 0))
        reply.textView.setSelectedRange(NSRange(location: 1, length: 0))
        try #require(window.makeFirstResponder(reply.textView))
        try await Self.choose(AppScene.secondAccount, in: open)
        try await open.showHeader(of: open.rooms[0])
        let other = try #require(controller.pane.composer)
        other.textView.insertText("other", replacementRange: NSRange(location: 0, length: 0))
        try #require(window.makeFirstResponder(other.textView))
        let item = try #require(controller.accountMenu().items.first { $0.representedObject as? String == open.account.key.rawValue })
        _ = NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item)
        window.sendEvent(try ComposerFocusRealWindowTests.key("b", window, code: 11))
        await open.scene.settle { controller.session?.surface.key == open.account.key && window.returningComposer == nil }
        _ = await open.scene.rest()
        let draft = controller.threadCard.composer
        let inThread = controller.split.isRightCardShown && draft?.textView.string == "abc" && window.firstResponder === draft?.textView
        let main = controller.pane.composer?.textView.string
        let left = other.textView.string
        await open.close()
        #expect(inThread)
        #expect(main == "main" && left == "other")
    }

    /// A destination in another account (a notification's click) whose session takes a moment to open lands nowhere
    /// once the person chose a conversation in the list meanwhile: the window stays on the person's choice. Without the
    /// order kept, the window switched account a moment later and threw the choice away.
    @Test func aDestinationInAnotherAccountLandingAfterAListChoiceIsDropped() async throws {
        let open = try await Self.launch()
        let window = open.window
        let first = open.account.key
        try await open.showHeader(of: open.rooms[0])
        let held = Self.holdFirstOpening(of: window)
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        window.navigate(to: .room(AppScene.secondAccount, .room(Self.others[1]), via: []))
        await open.scene.settle { held.gate.waiting == 1 }
        try await open.showHeader(of: open.rooms[1])

        held.gate.release()
        await open.scene.settle { held.firstLanded }
        _ = await open.scene.rest()
        let shown = (window.session?.surface.key, window.session?.shownRoom, window.header.content?.conversation)
        await open.close()

        #expect(shown.0 == first, "the window switched to \(String(describing: shown.0))")
        #expect(shown.1 == open.rooms[1])
        #expect(shown.2 == open.rooms[1].rawValue)
    }

    /// Two notifications clicked in quick succession: the first names a message of another account, whose session takes
    /// a moment to open; the second a conversation of the shown account, which shows at once. The first lands nowhere,
    /// and the window ends on the second.
    @Test func aMessageDestinationLandingAfterALaterDestinationIsDropped() async throws {
        let open = try await Self.launch()
        let window = open.window
        let first = open.account.key
        try await open.showHeader(of: open.rooms[0])
        let held = Self.holdFirstOpening(of: window)
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        window.navigate(to: .event(AppScene.secondAccount, Self.others[0], try EventId("$older:fabric.test"), .main))
        await open.scene.settle { held.gate.waiting == 1 }
        window.navigate(to: .room(first, .room(open.rooms[1]), via: []))
        await open.scene.settle { window.shownFacts?.room == open.rooms[1] }

        held.gate.release()
        await open.scene.settle { held.firstLanded }
        _ = await open.scene.rest()
        let shown = (window.session?.surface.key, window.session?.shownRoom)
        await open.close()

        #expect(shown.0 == first, "the window switched to \(String(describing: shown.0))")
        #expect(shown.1 == open.rooms[1])
    }

    /// Choosing the second account in the account tile's menu, then the shown one again before the second's session
    /// opened, leaves the window on the shown account: the person chose it last.
    @Test func anAccountSwitchLandingAfterALaterChoiceIsDropped() async throws {
        let open = try await Self.launch()
        let window = open.window
        let first = open.account.key
        try await open.showHeader(of: open.rooms[0])
        let held = Self.holdFirstOpening(of: window)
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        func choose(_ account: AccountKey) throws {
            let item = try #require(window.accountMenu().items.first { $0.representedObject as? String == account.rawValue })
            _ = NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item)
        }
        try choose(AppScene.secondAccount)
        await open.scene.settle { held.gate.waiting == 1 }
        try choose(first)
        _ = await open.scene.rest()

        held.gate.release()
        await open.scene.settle { held.firstLanded }
        _ = await open.scene.rest()
        let shown = (window.session?.surface.key, window.session?.shownRoom)
        await open.close()

        #expect(shown.0 == first, "the window switched to \(String(describing: shown.0))")
        #expect(shown.1 == open.rooms[0])
    }

    /// When the shown account is signed out or removed, the window switches to the next account in the menu's order,
    /// or to the sign-in when none is left (3.19): retiring the second account while the window shows it brings back
    /// the first; retiring the first then shows the sign-in.
    @Test func removingTheShownAccountSwitchesToTheNext() async throws {
        let open = try await Self.launch()
        let window = open.window
        let composition = open.composition
        let registry = try #require(composition.process?.registry)
        func retire(_ account: AccountKey) async throws {
            let row = try #require(try await registry.accounts().first { $0.key == account })
            _ = try await registry.transition(account, from: row.sequence, to: .retired(.sealingKeyLost))
        }
        try await Self.choose(AppScene.secondAccount, in: open)

        try await retire(AppScene.secondAccount)
        await open.scene.settle { window.session?.surface.key == open.account.key }
        let afterSecond = (window.session?.surface.key, window.signedInAccounts.map(\.key))
        try await retire(open.account.key)
        await open.scene.settle { composition.signIn != nil }
        let afterBoth = (window.session == nil, window.signedInAccounts.isEmpty)
        await open.close()

        #expect(afterSecond.0 == open.account.key)
        #expect(afterSecond.1 == [open.account.key])
        #expect(afterBoth.0)
        #expect(afterBoth.1)
    }

    /// The account tile's menu shows each account's Dock badge value as its item's badge (3.19): the second account's
    /// pending invitation gives its item a badge of 1; the first account, with nothing to read, has none.
    @Test func accountMenuListsAccountsWithSubtitlesAndBadges() async throws {
        let open = try await Self.launch { scene, second in
            try await scene.invite(to: try RoomId("!invite:fabric.test"), name: "Invite", in: second.key)
        }
        let dock = try #require(open.composition.dock)

        await open.scene.settle { dock.accounts.count == 2 && dock.badge == .count(1) }
        let items = open.window.accountMenu().items.filter { $0.representedObject is String }
        await open.close()

        #expect(items.map { $0.representedObject as? String } == [open.account.key.rawValue, AppScene.secondAccount.rawValue])
        #expect(items.first?.badge == nil)
        #expect(items.last?.badge?.itemCount == 1)
    }

    /// The account's own name is the server profile's display name, never a room's nickname (3.19, 3.3.4): the second
    /// account's member event in one room states "Noor", its profile "Noor Haddad", and the account menu, the profile
    /// menu and the own avatar's tooltip say "Noor Haddad". A rename on another device (a commit renaming the user's own
    /// member event) reads the profile again, and its new name replaces the old.
    @Test func ownNameIsTheProfilesAndFollowsARename() async throws {
        let open = try await Self.launch { scene, _ in
            scene.transport.answer(.get, Self.profilePath, status: 200, body: #"{"displayname":"Noor Haddad"}"#)
        }
        let window = open.window
        let first = open.session
        await open.scene.settle { first.ownName == UserText("Noor Haddad") }

        try await Self.choose(AppScene.secondAccount, in: open)
        let second = open.session
        await open.scene.settle { second.ownName != nil }
        let named = (
            second.ownName, window.accountMenu().items.first { $0.state == .on }?.title, window.profileMenu().items.first?.title,
            window.shell.rail.profileTile.toolTip
        )
        try await Self.choose(open.account.key, in: open)
        open.scene.transport.answer(.get, Self.profilePath, status: 200, body: #"{"displayname":"Renamed elsewhere"}"#)
        try await AccountPolicyCompositionTests.renameOwnMemberEvent(of: open, to: "Renamed elsewhere")
        await open.scene.settle { first.ownName == UserText("Renamed elsewhere") }
        let renamed = (first.ownName, window.shell.rail.profileTile.toolTip)
        await open.close()

        #expect(named.0 == UserText("Noor Haddad"))
        #expect(named.1 == "Noor Haddad")
        #expect(named.2 == "Noor Haddad")
        #expect(named.3 == "Noor Haddad")
        #expect(renamed.0 == UserText("Renamed elsewhere"))
        #expect(renamed.1 == "Renamed elsewhere")
    }

    /// Everything that names the account names it (3.19): with two signed-in accounts on one server the title adds the
    /// user ID ("Room 0 – @me:fabric.test"), with a conversation shown and without, and the search placeholder names the
    /// full user ID. With one account the title is the conversation's name (`windowTitleIsTheConversationName`)
    /// and the placeholder the server's (`findScopeEndsWithItsConversation`).
    @Test func windowTitleAndSearchPlaceholderNameTheAccount() async throws {
        let open = try await Self.launch()
        let window = open.window
        let user = AppScene.me.rawValue

        try await open.showHeader(of: open.rooms[0])
        let shown = (window.window?.title, window.toolbar.searchField.placeholderString)
        open.session.showNoRoom()
        let none = window.window?.title
        await open.close()

        #expect(shown.0 == "Room 0 – \(user)")
        #expect(shown.1 == "Search \u{2068}\(user)\u{2069}")
        #expect(none == "\(AppCopy.windowTitle) – \(user)")
    }

    /// The title and the search placeholder follow the signed-in accounts while the window keeps its account (3.19): with
    /// one account the title is the conversation's name and the placeholder names the server; a second account signing in
    /// on the same server adds the user ID to the title and makes the placeholder name the full user ID, without a switch;
    /// that account leaving takes both back.
    @Test func windowTitleAndSearchPlaceholderFollowTheSignedInAccounts() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        let window = open.window
        let user = AppScene.me.rawValue
        let server = AppScene.me.server.rawValue
        let registry = try #require(open.composition.process?.registry)
        try await open.showHeader(of: open.rooms[0])
        func named() -> (String?, String?) {
            (window.window?.title, window.toolbar.searchField.placeholderString)
        }
        let alone = named()

        let second = try await open.scene.signInSecondAccount(registry: registry)
        await open.scene.settle { window.signedInAccounts.count == 2 }
        let joined = (named(), window.session?.surface.key)
        let row = try #require(try await registry.accounts().first { $0.key == second.key })
        _ = try await registry.transition(second.key, from: row.sequence, to: .retired(.sealingKeyLost))
        await open.scene.settle { window.signedInAccounts.count == 1 }
        let left = named()
        await open.close()

        #expect(alone.0 == "Room 0")
        #expect(alone.1 == "Search \u{2068}\(server)\u{2069}")
        #expect(joined.0.0 == "Room 0 – \(user)")
        #expect(joined.0.1 == "Search \u{2068}\(user)\u{2069}")
        #expect(joined.1 == open.account.key)
        #expect(left.0 == "Room 0")
        #expect(left.1 == "Search \u{2068}\(server)\u{2069}")
    }

    /// The list header's scope name in the whole account opens the account menu, as Slack's workspace name opens its
    /// workspace menu (owner-01, sidebar/025): the same items as the account tile's, for the window's account at
    /// launch and for the account a switch brings in; choosing another account there switches the window. The profile
    /// names both scene accounts "Noor Haddad"; the second account's session is not open at launch, so its item shows
    /// its user ID until the switch opens it.
    @Test func listHeadersScopeNameOpensTheAccountMenu() async throws {
        let open = try await Self.launch { scene, _ in
            scene.transport.answer(.get, Self.profilePath, status: 200, body: #"{"displayname":"Noor Haddad"}"#)
        }
        let window = open.window
        let user = AppScene.me.rawValue
        let first = open.session
        func describe(_ menu: NSMenu?) -> [String] {
            (menu?.items ?? []).map { $0.isSeparatorItem ? "-" : "\($0.title)|\($0.state == .on ? "on" : "off")" }
        }
        await open.scene.settle { first.ownName == UserText("Noor Haddad") }

        let atLaunch = describe(open.session.list.header.scopeButton.scopeMenu())
        let item = try #require(open.session.list.header.scopeButton.scopeMenu()?.items.first { $0.representedObject as? String == AppScene.secondAccount.rawValue })
        let switches = window.statistics.accountSwitches
        _ = NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item)
        await open.scene.settle { window.statistics.accountSwitches == switches + 1 }
        let second = open.session
        await open.scene.settle { second.ownName == UserText("Noor Haddad") }
        let afterSwitch = describe(second.list.header.scopeButton.scopeMenu())
        let tile = describe(window.accountMenu())
        await open.close()

        #expect(atLaunch == ["fabric.test|off", "-", "Preferences|off", "-", "Noor Haddad|on", "\(user)|off", "Add account…|off", "Sign out…|off"])
        #expect(afterSwitch == ["fabric.test|off", "-", "Preferences|off", "-", "Noor Haddad|off", "Noor Haddad|on", "Add account…|off", "Sign out…|off"])
        #expect(afterSwitch == tile)
    }

    /// The path of the user's own profile, which both scene accounts share.
    static let profilePath = "/_matrix/client/v3/profile/@me:fabric.test"

    /// A locked account's window state swaps in and out with the account tile's switch ([S20], CR-W14-25): choosing the
    /// locked account shows its locked state at once, the search field, Back and Forward, the tabs and + disabled while
    /// the account tile still switches; choosing the first account again shows its list and conversation, all enabled.
    /// The window never showed the locked account unlocked. The second account's lock is stored before launch and its
    /// owner start is refused as locked (its requests to the account's rollback-marker document, told apart from the
    /// first account's by its own token), so nothing lifts it while the test runs; the
    /// restriction board also holds the lock, as a refused request reports it.
    @Test func lockedAccountWindowStateSwapsListAndTranscript() async throws {
        let secondToken = AccessToken("second-account-token")
        let open = try await Self.launch(secondToken: secondToken) { scene, second in
            let agent = try await AccountRegistry.open(scene.paths, writer: .agent, profile: .host, signals: LocalOnlySignals())
            try await agent.storeLock(AccountLock(reason: UserText("Locked while you were away")), for: second.key)
            for method in [HTTPMethod.get, .put] {
                scene.transport.answer(
                    method, pathPrefix: AppScene.rollbackMarkerPrefix, authorization: .bearer(secondToken), status: 401,
                    body: AccountRestrictionCompositionTests.lockedBody)
            }
        }
        let window = open.window
        let rail = window.shell.rail
        let process = try #require(open.composition.process)
        process.restrictions.apply(.restricted(AppScene.secondAccount, .locked, reason: UserText("Locked while you were away")))
        try await open.showHeader(of: open.rooms[0])

        try await Self.choose(AppScene.secondAccount, in: open)
        let locked = (
            window.lockedSlots.state, window.toolbar.searchField.isEnabled, rail.tabTiles.map { $0.isEnabled }, rail.createTile.isEnabled,
            rail.accountTile.isEnabled, window.canPerform(.newMessage)
        )
        try await Self.choose(open.account.key, in: open)
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        let active = (
            window.lockedSlots.state, window.toolbar.searchField.isEnabled, rail.tabTiles.map { $0.isEnabled }, rail.createTile.isEnabled,
            window.canPerform(.newMessage)
        )
        let stillLocked = Self.isLocked(open.composition.process?.restrictions.restriction(of: AppScene.secondAccount))
        await open.close()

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
    }

    /// A relaunch while the registry holds a lock draws the locked state from the first frame (3.3.5): the window's first
    /// lock state is `locked`, never an unlocked list first, and its shell actions are disabled. The server keeps refusing
    /// the account as locked, so nothing lifts the lock while the test reads.
    @Test func firstFrameAfterARelaunchIsAlreadyLocked() async throws {
        let clock = ManualTimeSource()

        let open = try await OpenWindow.launch(rooms: 1, time: clock, syncJitter: .none) { scene, account in
            let agent = try await AccountRegistry.open(scene.paths, writer: .agent, profile: .host, signals: LocalOnlySignals())
            try await agent.storeLock(AccountLock(reason: UserText("Locked while you were away")), for: account.key)
            scene.transport.answer(.get, AccountRestrictionCompositionTests.syncPath, status: 401, body: AccountRestrictionCompositionTests.lockedBody)
            AccountRestrictionCompositionTests.refuseTheOwnersStartAsLocked(on: scene.transport)
        }
        let window = open.window
        let shown = window.lockedSlots.state
        let field = window.toolbar.searchField.isEnabled
        let tabs = window.shell.rail.tabTiles.map { $0.isEnabled }
        let stillLocked = Self.isLocked(open.composition.process?.restrictions.restriction(of: open.account.key))
        await open.close()

        #expect(stillLocked)
        #expect(shown == .locked)
        #expect(field == false)
        #expect(tabs.allSatisfy { !$0 })
    }

    /// A store that cannot open shows its full page ([S31], 3.3.5): no account session, the toolbar hidden, the list
    /// pane collapsed so the one card starts after the rail, the page's symbol, headline, sentence and Open Storage
    /// Settings… in the card, and only the account tile on the rail, which names the account whose store it is: its
    /// server's letter's VoiceOver label is the user ID, with no tooltip (Slack's switcher card stands for it), so another
    /// account can be chosen from it.
    @Test func storeCannotOpenShowsTheFullPage() async throws {
        let scene = try AppScene(time: nil, syncJitter: .none)
        let account = try await scene.signIn()
        try Data(repeating: 0x5A, count: 8_192).write(to: StoreLocation(root: scene.paths, account: account.key).paths.store)
        let composition = scene.composition()

        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let window = try #require(composition.window)
        let page = window.storePage
        let rail = window.shell.rail
        let reading = (
            window.session == nil, Self.isHidden(window.toolbar.state), window.split.listItem.isCollapsed, window.split.isRightCardShown,
            rail.accountTile.isHidden, (rail.tabTiles + [rail.createTile, rail.profileTile]).allSatisfy(\.isHidden)
        )
        let tile = (untipped(rail.accountTile), rail.accountTile.accessibilityLabel(), window.storePageAccount)
        _ = await scene.quit(composition, run: run)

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
        #expect(tile.0)
        #expect(tile.1 == AppScene.me.rawValue)
        #expect(tile.2 == account.key)
    }

    /// Another process holds the account's store at launch past the readers' busy wait, as a connection in exclusive
    /// locking mode does (N28L-26: a lock of 12 s at launch made the window "Fabric Can't Read This Account", still up
    /// 48 s after the lock went): meanwhile the window says Fabric is opening the account and never shows the store
    /// page; once the lock is let go the window's next try, `storeRetryWaits`' first wait on the scene's clock, shows the
    /// account with no click, its list back.
    @Test func aStoreHeldAtLaunchOpensByItselfOnceLetGo() async throws {
        let scene = try AppScene(time: nil, syncJitter: .none)
        let account = try await scene.signIn()
        let store = StoreLocation(root: scene.paths, account: account.key).paths.store
        let lock = try SQLiteConnection(path: store.path(percentEncoded: false), mode: .existingOnly)
        try lock.execute("PRAGMA locking_mode=EXCLUSIVE")
        try lock.execute("BEGIN EXCLUSIVE")
        let composition = scene.composition()

        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let window = try #require(composition.window)
        await scene.settle { window.storeWaitAccount == account.key || window.storePage != nil }
        let held = (window.storePage == nil, window.session == nil, window.pane.content.statusText, untipped(window.shell.rail.accountTile))
        try lock.execute("ROLLBACK")
        lock.close()
        await scene.time.advance(by: MainWindowController.storeRetryWaits[0])
        await scene.settle { window.session != nil }
        let opened = (window.session?.surface.key, window.storePage == nil, window.storeWaitAccount, window.split.listItem.isCollapsed)
        _ = await scene.quit(composition, run: run)

        #expect(held.0 && held.1, "\(held)")
        #expect(held.2 == BannerCopy.text(of: .openingAccount))
        #expect(held.3)
        #expect(opened.0 == account.key)
        #expect(opened.1 && opened.2 == nil && opened.3 == false, "\(opened)")
    }

    /// A store that cannot be read at launch, whose page shows, and that can be read again later (a damaged file put
    /// right, N28L-26's page that stayed up): the page's next try, `storeRetryWaits`' first wait on, an activation of the
    /// app at once, or a choice of the account in the account tile's menu, shows the account, the page down and the list
    /// pane back.
    @Test(arguments: StoreReturn.allCases)
    func aStoreReadableAgainAfterLaunchTakesItsPageDown(by way: StoreReturn) async throws {
        let scene = try AppScene(time: nil, syncJitter: .none)
        let account = try await scene.signIn()
        let store = StoreLocation(root: scene.paths, account: account.key).paths.store
        let readable = try Data(contentsOf: store)
        try Data(repeating: 0x5A, count: 8_192).write(to: store)
        let composition = scene.composition()

        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let window = try #require(composition.window)
        let atLaunch = (window.storePage?.kind, window.session == nil)
        try readable.write(to: store)
        switch way {
        case .waiting:
            await scene.time.advance(by: MainWindowController.storeRetryWaits[0])
        case .activation:
            await composition.activated()
        case .accountMenu:
            let item = try #require(window.accountMenu().items.first { $0.representedObject as? String == account.key.rawValue })
            _ = NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item)
        }
        await scene.settle { window.session != nil }
        let reopened = (window.session?.surface.key, window.storePage == nil, window.storePageAccount, window.split.listItem.isCollapsed)
        _ = await scene.quit(composition, run: run)

        #expect(atLaunch.0 == .storeUnavailable && atLaunch.1)
        #expect(reopened.0 == account.key)
        #expect(reopened.1 && reopened.2 == nil && reopened.3 == false, "\(reopened)")
    }

    /// Choosing an account whose store cannot open, from the account tile's menu, shows its store page (3.19, [S31]): no
    /// session, the page up, the menu checking that account and the tile naming it; the tile still switches, so choosing
    /// the first account brings back its conversation and takes the page down. A link to that account's conversation
    /// shows its store page too.
    @Test func choosingAnAccountWhoseStoreCannotOpenShowsItsStorePage() async throws {
        let open = try await Self.launch { scene, second in
            try Data(repeating: 0x5A, count: 8_192).write(to: StoreLocation(root: scene.paths, account: second.key).paths.store)
        }
        let window = open.window
        let first = open.account.key
        let second = AppScene.secondAccount
        try await open.showHeader(of: open.rooms[0])
        func checked() -> [String] {
            window.accountMenu().items.filter { $0.state == .on }.compactMap { $0.representedObject as? String }
        }

        try await Self.choose(second, in: open)
        let onPage = (window.session == nil, window.storePage?.kind, window.storePageAccount, checked(), untipped(window.shell.rail.accountTile))
        try await Self.choose(first, in: open)
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        let back = (window.session?.surface.key, window.storePage == nil, window.storePageAccount, checked())
        window.navigate(to: .room(second, .room(Self.others[0]), via: []))
        await open.scene.settle { window.storePage != nil }
        let linked = (window.session == nil, window.storePageAccount)
        await open.close()

        #expect(onPage.0)
        #expect(onPage.1 == .storeUnavailable)
        #expect(onPage.2 == second)
        #expect(onPage.3 == [second.rawValue])
        #expect(onPage.4)
        #expect(back.0 == first)
        #expect(back.1)
        #expect(back.2 == nil)
        #expect(back.3 == [first.rawValue])
        #expect(linked.0)
        #expect(linked.1 == second)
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

/// How an account whose store page shows comes back once its store can be read.
enum StoreReturn: CaseIterable, Sendable {
    /// The window's next try, on the scene's clock.
    case waiting
    /// The app becoming active.
    case activation
    /// A choice of the account in the account tile's menu.
    case accountMenu
}

/// Whether the account tile carries no tooltip of either kind, as Slack's workspace tile shows its switcher instead.
@MainActor
private func untipped(_ tile: RailTileButton) -> Bool {
    tile.toolTip == nil && tile.slackTooltip == nil
}
