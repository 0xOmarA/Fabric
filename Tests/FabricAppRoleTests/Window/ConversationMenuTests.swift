import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The Conversation menu's gated items in the production window (DESIGN.md 3.29, CR-W14-24, owner decision 15): each is
/// hidden where its fact says the action cannot work and disabled only for a temporary state, the menu reads the facts
/// as it opens (`menuNeedsUpdate(_:)`), and the edits it records reach the store as intents.
///
/// Weaker oracle than the row's tuwunel checks: the store is seeded through DC's writers and the requests are read as
/// the intents the owner imported, not from the fault proxy's log.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ConversationMenuTests {
    /// For a member Move to Low Priority sits right after Pin with no key; over a pinned conversation choosing it records
    /// the favourite's removal and then the low-priority tag; over a conversation whose tags hold `m.lowpriority` the
    /// item reads Remove from Low Priority and records one removal. The title follows the stored tags.
    @Test func lowPriorityItemFollowsTheTagAndTheAccount() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2) { scene, account in
            try await scene.tag(try RoomId("!room0:fabric.test"), ["m.favourite"], in: account.key)
            try await scene.tag(try RoomId("!room1:fabric.test"), ["m.lowpriority"], in: account.key)
        }
        await open.waitUntilOwned()
        let menu = try open.conversationMenu()
        try await open.show(open.rooms[0])
        let pinned = open.items(of: menu)

        // Act
        open.window.router.perform(.toggleLowPriority, sender: pinned.lowPriority)
        let edits = try await RoomActionsCompositionTests.waitForTagEdits(2, open, open.rooms[0])
        try await open.show(open.rooms[1])
        let low = open.items(of: menu)
        open.window.router.perform(.toggleLowPriority, sender: low.lowPriority)
        let removal = try await RoomActionsCompositionTests.waitForTagEdits(1, open, open.rooms[1])
        await open.close()

        // Assert
        #expect(pinned.titles.firstIndex(of: "Move to Low Priority") == pinned.titles.firstIndex(of: "Unpin").map { $0 + 1 })
        #expect(pinned.lowPriorityKey.isEmpty)
        #expect(pinned.lowPriorityTitle == "Move to Low Priority")
        #expect(pinned.enabledLowPriority)
        #expect(edits == [.roomTags(open.rooms[0], .remove(.favourite)), .roomTags(open.rooms[0], .add(.lowPriority, nil))])
        #expect(low.lowPriorityTitle == "Remove from Low Priority")
        #expect(low.visible(["Pin"]))
        #expect(removal == [.roomTags(open.rooms[1], .remove(.lowPriority))])
    }

    /// The tagged copy of a room uses the same special-tag action as its Favourites or Low Priority copy.
    @Test func sidebarCopiesHaveOneSpecialTagAction() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2) { scene, account in
            try await scene.tag(try RoomId("!room0:fabric.test"), ["m.favourite", "u.Reading"], in: account.key)
            try await scene.tag(try RoomId("!room1:fabric.test"), ["m.lowpriority", "u.Reading"], in: account.key)
        }
        await open.waitUntilOwned()
        try await open.show(open.rooms[0])
        let list = open.session.list
        await open.scene.settle { list.displayed.contains { $0.id == open.rooms[1] && $0.section == .lowPriority } }
        list.toggle(.lowPriority)

        // Act
        let favourite = try #require(list.rows.first { $0.id == .room(open.rooms[0], .favourites) })
        let taggedFavourite = try #require(list.rows.first { $0.id == .room(open.rooms[0], .userTag("Reading")) })
        let lowPriority = try #require(list.rows.first { $0.id == .room(open.rooms[1], .lowPriority) })
        let taggedLow = try #require(list.rows.first { $0.id == .room(open.rooms[1], .userTag("Reading")) })
        let favouriteTitles = [list.rowMenu(favourite), list.rowMenu(taggedFavourite)].map { $0?.items.map(\.title) }
        // A room's low priority item sits in its notification section's More options ›.
        let lowTitles = [list.rowMenu(lowPriority), list.rowMenu(taggedLow)].map { $0?.items.flatMap { [$0] + ($0.submenu?.items ?? []) }.map(\.title) }
        let taggedMenu = try #require(list.rowMenu(taggedFavourite))
        let action = try #require(taggedMenu.items.firstIndex { $0.title == "Unstar room" })
        taggedMenu.performActionForItem(at: action)
        let recorded = try await RoomActionsCompositionTests.waitForTagEdits(1, open, open.rooms[0])
        await open.close()

        // Assert
        #expect(favouriteTitles[0] == favouriteTitles[1] && favouriteTitles[0]?.contains("Unstar room") == true)
        #expect(lowTitles[0] == lowTitles[1] && lowTitles[0]?.contains("Remove from low priority") == true)
        #expect(recorded == [.roomTags(open.rooms[0], .remove(.favourite))])
    }

    /// The shown conversation's Tags menus keep the account's choices and its own checks after the sidebar moves to a
    /// space that holds neither the room nor either tag (C-268).
    @Test func tagChoicesAndChecksSurviveLeavingTheRoomsScope() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 3, space: "Walking", spaceChildren: [2]) { scene, account in
            try await scene.tag(try RoomId("!room0:fabric.test"), ["u.Reading"], in: account.key)
            try await scene.tag(try RoomId("!room1:fabric.test"), ["u.Reference"], in: account.key)
        }
        await open.waitUntilOwned()
        try await open.show(open.rooms[0])
        let list = open.session.list
        await open.scene.settle { list.displayed.contains { $0.id == open.rooms[1] } }
        let space = try RoomId("!space:fabric.test")

        // Act
        open.session.listModel.setFilter(.space(space))
        await open.scene.settle {
            if case .space(let shown, _, _) = list.scope { return shown == space }
            return false
        }
        let visible = list.displayed.map(\.id)
        let tags = open.window.menuBar.tagsMenu
        open.window.menuBar.menuNeedsUpdate(tags)
        let header = try #require(open.window.headerMenu()?.items.first { $0.title == "Tags" }?.submenu)
        let states = [tags, header].map { menu in
            [menu.item(withTitle: "Reading")?.state, menu.item(withTitle: "Reference")?.state]
        }
        await open.close()

        // Assert
        #expect(!visible.contains(open.rooms[0]) && !visible.contains(open.rooms[1]))
        #expect(states == [[.on, .off], [.on, .off]])
    }

    /// A shown tag name stands for every key behind it: one item, checked where the room has either key, cleared of both
    /// in one press, and added with the account's `u.` key (C-267).
    @Test func oneTagsItemCoversEveryKeyOfItsName() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2) { scene, account in
            try await scene.tag(try RoomId("!room0:fabric.test"), ["work", "u.work"], in: account.key)
        }
        await open.waitUntilOwned()
        let list = open.session.list
        await open.scene.settle {
            list.rows.contains { $0.id == .room(open.rooms[0], .userTag("work")) } && list.rows.contains { $0.id == .room(open.rooms[1], .rooms) }
        }
        let tagged = try #require(list.rows.first { $0.id == .room(open.rooms[0], .userTag("work")) })
        let plain = try #require(list.rows.first { $0.id == .room(open.rooms[1], .rooms) })

        // Act
        let taggedMenu = try #require(list.rowMenu(tagged)?.items.first { $0.title == "Tags" }?.submenu)
        let plainMenu = try #require(list.rowMenu(plain)?.items.first { $0.title == "Tags" }?.submenu)
        let taggedStates = taggedMenu.items.filter { $0.title == "work" }.map(\.state)
        let plainStates = plainMenu.items.filter { $0.title == "work" }.map(\.state)
        plainMenu.performActionForItem(at: try #require(plainMenu.items.firstIndex { $0.title == "work" }))
        let added = try await RoomActionsCompositionTests.waitForTagEdits(1, open, open.rooms[1])
        taggedMenu.performActionForItem(at: try #require(taggedMenu.items.firstIndex { $0.title == "work" }))
        let removed = try await RoomActionsCompositionTests.waitForTagEdits(2, open, open.rooms[0])
        await open.close()

        // Assert
        #expect(taggedStates == [.on] && plainStates == [.off])
        #expect(added == [.roomTags(open.rooms[1], .add(.unknown("u.work"), nil))])
        #expect(removed.count == 2)
        #expect(removed.contains(.roomTags(open.rooms[0], .remove(.unknown("work")))))
        #expect(removed.contains(.roomTags(open.rooms[0], .remove(.unknown("u.work")))))
    }

    /// For a guest Pin, Hide Alerts, Move to Low Priority and Tags › are hidden, since they need a full account, and
    /// Mark as Unread (the conversation is read) and Copy Link to Conversation stay. Assigning ⌥⌘M still explains
    /// why a guest cannot change alerts and records nothing. With no conversation shown it only beeps.
    @Test func pinAndAlertItemsFollowTheAccount() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: .guest)
        try await open.show(open.rooms[0])
        let menu = try open.conversationMenu()
        let shown = open.items(of: menu)
        let window = try #require(open.window.window)
        let command = WindowShortcuts.hideAlerts
        let bindings = ShortcutBindings.shared
        let saved = bindings.keys(for: command)
        defer { bindings.set(saved, for: command) }
        let chord = MenuKeyEquivalent("m", [.command, .option])
        let key = try #require(Self.key(chord.key, chord.modifiers.mask, in: window))

        // Act
        let assigned = bindings.set([chord], for: command)
        let answered = open.window.answerHiddenKey(key)
        let explained = open.window.statistics.fullAccountExplanations
        let informed = open.scene.prompts.informations
        open.session.showNoRoom()
        let silent = open.window.answerHiddenKey(key)
        let beeps = open.scene.sounds.played
        let intents = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(shown.hidden(["Pin", "Unpin", "Hide Alerts", "Move to Low Priority", "Tags"]))
        #expect(shown.visible(["Mark as Unread", "Copy Link to Conversation"]))
        #expect(assigned == .available && answered == .handled)
        #expect(explained == 1)
        #expect(informed == ["Guest accounts can't change alerts."])
        #expect(silent == .handled)
        #expect(beeps == [.beep])
        #expect(intents.contains("sync.sharedDocumentEdit") == false)
    }

    /// For a member with no conversation, and with an invite selected, Pin, Hide Alerts, Move to Low Priority, Tags ›
    /// and Mark as Read are drawn and disabled, Move to Low Priority reading so; the call items are hidden over the
    /// invite.
    @Test func tagItemsAreDisabledWithoutAJoinedConversation() async throws {
        // Arrange
        let invite = try RoomId("!invite:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.invite(to: invite, name: "Invited", in: account.key)
        }
        await open.commandsSettled()
        open.session.showNoRoom()
        let menu = try open.conversationMenu()

        // Act
        let none = open.items(of: menu)
        try await open.show(invite, expecting: .invited)
        let invited = open.items(of: menu)
        await open.close()

        // Assert
        for reading in [none, invited] {
            #expect(reading.visible(["Pin", "Hide Alerts", "Move to Low Priority", "Tags"]))
            #expect(reading.enabledLowPriority == false)
            #expect(reading.enabled("Pin") == false)
            #expect(reading.visible(["Mark as Read"]))
            #expect(reading.enabled("Mark as Read") == false)
        }
        #expect(none.visible(["Start Video Call", "Start Voice Call", "Share My Screen…"]))
        #expect(invited.hidden(["Start Video Call", "Start Voice Call", "Share My Screen…"]))
    }

    /// Over a held conversation (the account left it) every joined-room item of the menu is hidden, Leave Conversation…
    /// included, and Copy Link to Conversation stays.
    @Test func conversationMenuFollowsHeldConversations() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2) { scene, account in
            try await scene.leave(try RoomId("!room1:fabric.test"), sender: AppScene.alice, reason: nil, in: account.key)
        }
        let menu = try open.conversationMenu()

        // Act
        try await open.show(open.rooms[1], expecting: .held)
        let held = open.items(of: menu)
        await open.close()

        // Assert
        #expect(
            held.hidden([
                "Pin", "Unpin", "Mark as Read", "Mark as Unread", "Hide Alerts", "Move to Low Priority", "Tags", "Start Video Call", "Start Voice Call",
                "Share My Screen…", "Jump to Date…", "Leave Conversation…", "Reply…", "Tapback…",
            ]))
        #expect(held.visible(["Copy Link to Conversation"]))
        #expect(open.window.menuRules.callItem == .hidden)
    }

    /// In a two-member conversation the Conversation menu holds Start Video Call, Start Voice Call and Share My Screen…
    /// in that order and the header's call button offers its placing menu [D26]; in a three-member conversation all of
    /// them are hidden. Each reading waits for the room's call facts (`showWithCallFacts`), which the session reads after
    /// the menu's facts.
    @Test func callItemsAreOfferedOnlyWhereACallCanBePlaced() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, crowdedIn: [1])
        let menu = try open.conversationMenu()

        // Act
        try await open.showWithCallFacts(open.rooms[0])
        let pair = open.items(of: menu)
        let pairButton = open.window.menuRules.callItem
        let startEnabled = pair.enabled("Start Video Call")
        try await open.showWithCallFacts(open.rooms[1])
        let three = open.items(of: menu)
        let threeButton = open.window.menuRules.callItem
        await open.close()

        // Assert
        let calls = pair.titles.filter { ["Start Video Call", "Start Voice Call", "Share My Screen…"].contains($0) }
        #expect(calls == ["Start Video Call", "Start Voice Call", "Share My Screen…"])
        #expect(pairButton == .menu(.enabled))
        #expect(startEnabled)
        #expect(three.hidden(["Start Video Call", "Start Voice Call", "Share My Screen…"]))
        #expect(threeButton == .hidden)
    }

    /// A key-down of `character` with `modifiers` addressed to `window`.
    static func key(_ character: String, _ modifiers: NSEvent.ModifierFlags, in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: 0)
    }
}

/// The Conversation menu's items as the menu showed them when it was updated: titles, hidden and enabled states are read
/// then, so a later update of the same menu (another conversation shown) does not change a reading taken before it.
@MainActor
struct MenuReading {
    /// The items, separators left out.
    let items: [NSMenuItem]
    /// The titles of the shown items, in order.
    let titles: [String]
    /// The shown items' titles that were enabled.
    private let enabledTitles: Set<String>
    /// Move to Low Priority or Remove from Low Priority, the item itself (a sender for its action).
    let lowPriority: NSMenuItem
    /// Its title then.
    let lowPriorityTitle: String
    /// Its key equivalent then.
    let lowPriorityKey: String
    /// Whether it was enabled.
    let enabledLowPriority: Bool

    /// A reading of `items` now, validated by `router`.
    init(items: [NSMenuItem], router: FabricMenuRouter) {
        self.items = items
        let shown = items.filter { !$0.isHidden }
        titles = shown.map(\.title)
        enabledTitles = Set(shown.filter { router.validateMenuItem($0) }.map(\.title))
        lowPriority = items.first { $0.action == FabricMenuAction.toggleLowPriority.selector } ?? NSMenuItem()
        lowPriorityTitle = lowPriority.title
        lowPriorityKey = lowPriority.keyEquivalent
        enabledLowPriority = router.validateMenuItem(lowPriority)
    }

    /// Whether the shown item `title` was enabled.
    func enabled(_ title: String) -> Bool {
        enabledTitles.contains(title)
    }

    /// Whether no shown item has one of `titles`.
    func hidden(_ titles: [String]) -> Bool {
        titles.allSatisfy { !self.titles.contains($0) }
    }

    /// Whether every one of `titles` is shown.
    func visible(_ titles: [String]) -> Bool {
        titles.allSatisfy { self.titles.contains($0) }
    }
}

/// What a conversation is expected to read as once shown.
enum ShownExpectation {
    /// Joined.
    case joined
    /// An invite.
    case invited
    /// Held.
    case held
}

extension OpenWindow {
    /// The Conversation menu of the window's menu bar.
    func conversationMenu() throws -> NSMenu {
        try #require(window.menuBar.menu(.conversation))
    }

    /// The items of `menu` after its `menuNeedsUpdate(_:)`.
    func items(of menu: NSMenu) -> MenuReading {
        window.menuBar.menuNeedsUpdate(menu)
        return MenuReading(items: menu.items.filter { !$0.isSeparatorItem }, router: window.router)
    }

    /// Shows `room` and waits until the window's menu facts read it as `expecting`.
    func show(_ room: RoomId, expecting: ShownExpectation = .joined) async throws {
        session.open(room, origin: .keyboard)
        await scene.settle {
            switch (window.conversation, expecting) {
            case (.joined, .joined), (.invited, .invited), (.held, .held): true
            default: false
            }
        }
    }

    /// Shows `room` and waits until the window holds its call facts as well: the menu's facts, then the call peer the
    /// session reads after them (`AccountSession.callPeer`), which Start Video Call and Start Voice Call are enabled by
    /// (`canPerformCall`). The wait is the scene's: it ends when the read lands, or fails once the scene rests without it.
    func showWithCallFacts(_ room: RoomId) async throws {
        try await show(room)
        let session = session
        await scene.settle {
            if case .known(room, _) = session.callPeer { true } else { false }
        }
    }
}

extension MenuConversation {
    /// The joined conversation's tags; nil for any other state.
    var tags: StoredRoomTags? {
        guard case .joined(let facts) = self else {
            return nil
        }
        return facts.tags
    }
}
