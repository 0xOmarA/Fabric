import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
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
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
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
        try await open.scene.waitForTagEdits(2, of: open.account.key, feed: open.session.surface.feed)
        let edits = try await open.scene.tagEdits(of: open.account.key)
        try await open.show(open.rooms[1])
        let low = open.items(of: menu)
        open.window.router.perform(.toggleLowPriority, sender: low.lowPriority)
        try await open.scene.waitForTagEdits(3, of: open.account.key, feed: open.session.surface.feed)
        let removal = try await open.scene.tagEdits(of: open.account.key).dropFirst(2)
        await open.close()

        // Assert
        #expect(pinned.titles.firstIndex(of: "Move to Low Priority") == pinned.titles.firstIndex(of: "Unpin").map { $0 + 1 })
        #expect(pinned.lowPriority.keyEquivalent.isEmpty)
        #expect(pinned.lowPriority.title == "Move to Low Priority")
        #expect(pinned.enabledLowPriority)
        #expect(edits == ["remove m.favourite", "add m.lowpriority"])
        #expect(low.lowPriority.title == "Remove from Low Priority")
        #expect(low.visible(["Pin"]))
        #expect(Array(removal) == ["remove m.lowpriority"])
    }

    /// For a guest Pin, Hide Alerts, Move to Low Priority and Tags › are hidden, since they need a full account, and
    /// Mark as Read and Copy Link to Conversation stay; ⌥⌘M then shows the explanation that guest accounts can't change
    /// alerts and records nothing, and with no conversation shown it only beeps.
    @Test func pinAndAlertItemsFollowTheAccount() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: .guest)
        try await open.show(open.rooms[0])
        let menu = try open.conversationMenu()
        let shown = open.items(of: menu)
        let window = try #require(open.window.window)
        let key = try #require(Self.key("m", [.command, .option], in: window))

        // Act
        let answered = open.window.answerHiddenKey(key)
        let explained = open.window.statistics.fullAccountExplanations
        let informed = open.scene.prompts.informations
        open.session.showNoRoom()
        let silent = open.window.answerHiddenKey(key)
        let beeps = open.window.statistics.beeps
        let intents = try await open.scene.intentKinds(of: open.account.key)
        await open.close()

        // Assert
        #expect(shown.hidden(["Pin", "Unpin", "Hide Alerts", "Move to Low Priority", "Tags"]))
        #expect(shown.visible(["Mark as Read", "Copy Link to Conversation"]))
        #expect(answered == .handled)
        #expect(explained == 1)
        #expect(informed == ["Guest accounts can't change alerts."])
        #expect(silent == .handled)
        #expect(beeps == 1)
        #expect(intents.contains("sync.sharedDocumentEdit") == false)
    }

    /// For a member with no conversation, and with an invite selected, Pin, Hide Alerts, Move to Low Priority and
    /// Tags › are drawn and disabled, Move to Low Priority reading so; the call items are hidden over the invite.
    @Test func tagItemsAreDisabledWithoutAJoinedConversation() async throws {
        // Arrange
        let invite = try RoomId("!invite:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.invite(to: invite, name: "Invited", in: account.key)
        }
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
                "Pin", "Unpin", "Mark as Read", "Hide Alerts", "Move to Low Priority", "Tags", "Start Video Call", "Start Voice Call",
                "Share My Screen…", "Jump to Date…", "Leave Conversation…", "Reply…", "Tapback…",
            ]))
        #expect(held.visible(["Copy Link to Conversation"]))
        #expect(open.window.toolbar.currentIdentifiers.contains(MainToolbar.call) == false)
    }

    /// In a two-member conversation the Conversation menu holds Start Video Call, Start Voice Call and Share My Screen…
    /// in that order and the toolbar holds the call item; in a three-member conversation all of them are hidden.
    @Test func callItemsAreOfferedOnlyWhereACallCanBePlaced() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, crowdedIn: [1])
        let menu = try open.conversationMenu()

        // Act
        try await open.show(open.rooms[0])
        let pair = open.items(of: menu)
        let pairToolbar = open.window.toolbar.currentIdentifiers
        let startEnabled = pair.enabled("Start Video Call")
        try await open.show(open.rooms[1])
        let three = open.items(of: menu)
        let threeToolbar = open.window.toolbar.currentIdentifiers
        await open.close()

        // Assert
        let calls = pair.titles.filter { ["Start Video Call", "Start Voice Call", "Share My Screen…"].contains($0) }
        #expect(calls == ["Start Video Call", "Start Voice Call", "Share My Screen…"])
        #expect(pairToolbar.contains(MainToolbar.call))
        #expect(startEnabled)
        #expect(three.hidden(["Start Video Call", "Start Voice Call", "Share My Screen…"]))
        #expect(threeToolbar.contains(MainToolbar.call) == false)
    }

    /// A key-down of `character` with `modifiers` addressed to `window`.
    static func key(_ character: String, _ modifiers: NSEvent.ModifierFlags, in window: NSWindow) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: character, charactersIgnoringModifiers: character, isARepeat: false, keyCode: 0)
    }
}

/// The Conversation menu's items as the menu shows them once it was updated.
@MainActor
struct MenuReading {
    /// The items, separators left out.
    let items: [NSMenuItem]
    /// The router validating them.
    let router: FabricMenuRouter

    /// The titles of the shown items, in order.
    var titles: [String] {
        items.filter { !$0.isHidden }.map(\.title)
    }

    /// Move to Low Priority or Remove from Low Priority.
    var lowPriority: NSMenuItem {
        items.first { $0.action == FabricMenuAction.toggleLowPriority.selector } ?? NSMenuItem()
    }

    /// Whether the low priority item is enabled.
    var enabledLowPriority: Bool {
        router.validateMenuItem(lowPriority)
    }

    /// Whether the shown item `title` is enabled.
    func enabled(_ title: String) -> Bool {
        guard let item = items.first(where: { $0.title == title && !$0.isHidden }) else {
            return false
        }
        return router.validateMenuItem(item)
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

extension AppScene {
    /// The room-tag edits `account`'s store holds as intents, oldest first, each as "add tag" or "remove tag".
    func tagEdits(of account: AccountKey) async throws -> [String] {
        let payloads = try await read(account) { snapshot throws(StoreFailure) in try snapshot.query(TagEditPayloads.all, NoBindings()) }
        return payloads.compactMap { bytes in
            let text = String(decoding: bytes, as: UTF8.self)
            guard text.contains("roomTags") else {
                return nil
            }
            let verb = text.contains("\"add\"") ? "add" : "remove"
            let tag = ["m.favourite", "m.lowpriority"].first { text.contains($0) } ?? "?"
            return "\(verb) \(tag)"
        }
    }

    /// Waits until `account`'s store holds `count` room-tag edits, reading again at every commit of `feed`.
    func waitForTagEdits(_ count: Int, of account: AccountKey, feed: ChangeFeed) async throws {
        let subscription = feed.subscribeToEveryCommit()
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while try await tagEdits(of: account).count < count {
            guard await wakeups.next() != nil else {
                return
            }
            _ = subscription.drain()
        }
    }
}

/// The payloads of the shared-document edits, oldest first.
enum TagEditPayloads: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The payload.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT payload FROM intent WHERE kind = 'sync.sharedDocumentEdit' ORDER BY created_commit, lane_seq" }
    /// `work`.
    var module: SchemaModuleID { SchemaModuleID("work") }
}
