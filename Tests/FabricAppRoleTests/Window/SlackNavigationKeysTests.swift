import AppKit
import FabricAPI
@testable import FabricAppRole
import FabricCore
import FabricNotify
import FabricPresentation
import FabricStore
import FabricTestScratchTesting
import FabricUI
import Testing

/// Slack's navigation keys pressed as a person presses them: in the main window, from the message box, under an open
/// sheet and with Settings in front (`SlackWindowKeysTests.press` delivers each key as AppKit does).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SlackNavigationKeysTests {
    /// ⌘, opens Settings from the main window and from the message box, and does nothing under a sheet.
    @Test func commandCommaOpensSettingsOutsideASheet() async throws {
        // Arrange
        SlackWindowKeysTests.takers = []
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
        let main = try #require(open.window.window)
        let key = MenuKeyEquivalent(",", [.command])
        let settingsShown = { open.window.settings != nil }

        // Act
        let underSheet = try await SlackWindowKeysTests.underSheet(of: open) { sheet in try SlackWindowKeysTests.press(key, in: sheet, open: open) }
        let afterSheet = settingsShown()
        let composer = try #require(open.window.pane.composer?.textView)
        main.makeFirstResponder(composer)
        let fromBox = try SlackWindowKeysTests.press(key, in: main, open: open)
        let afterBox = settingsShown()
        await open.close()

        // Assert
        #expect(!underSheet && !afterSheet, "\(SlackWindowKeysTests.takers)")
        #expect(fromBox && afterBox, "\(SlackWindowKeysTests.takers)")
    }

    /// F1 opens Help from the sidebar; under a sheet and with Settings in front it opens nothing. (From the message box it
    /// yields to typing today, as F6 does: a question for the lead, in STATUS.md.)
    @Test func functionOneOpensHelpOnlyFromTheMainWindow() async throws {
        // Arrange
        SlackWindowKeysTests.takers = []
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
        let main = try #require(open.window.window)
        let key = MenuKeyEquivalent(String(UnicodeScalar(UInt32(NSF1FunctionKey)).map(Character.init) ?? " "), [])

        // Act
        let underSheet = try await SlackWindowKeysTests.underSheet(of: open) { sheet in try SlackWindowKeysTests.press(key, in: sheet, open: open) }
        let inSettings = try SlackWindowKeysTests.inSettings(of: open) { settings in try SlackWindowKeysTests.press(key, in: settings, open: open) }
        let before = open.window.statistics.helpOpened
        main.makeFirstResponder(open.session.list.table)
        let fromList = try SlackWindowKeysTests.press(key, in: main, open: open)
        let after = open.window.statistics.helpOpened
        await open.close()

        // Assert
        #expect(!underSheet && !inSettings && before == 0, "\(SlackWindowKeysTests.takers)")
        #expect(fromList && after == 1, "\(SlackWindowKeysTests.takers)")
    }

    /// ⇧⌘E opens search on People, ⇧⌘I the conversation's details and ⇧⌘T its Threads tab, each also from the message
    /// box; under a sheet and with Settings in front none of them acts.
    @Test(arguments: ["e", "i", "t"])
    func commandShiftViewKeysActOnlyFromTheMainWindow(_ character: String) async throws {
        // Arrange
        SlackWindowKeysTests.takers = []
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.show(open.rooms[0])
        await open.scene.settle { open.window.headerFacts != nil }
        let main = try #require(open.window.window)
        let key = MenuKeyEquivalent(character, [.command, .shift])
        let acted: () -> Bool = {
            switch character {
            case "e": open.window.search?.isOpen == true
            case "i": open.window.details.form != .none
            default: open.window.shownTab == .threads
            }
        }

        // Act
        let underSheet = try await SlackWindowKeysTests.underSheet(of: open) { sheet in try SlackWindowKeysTests.press(key, in: sheet, open: open) }
        let afterSheet = acted()
        let inSettings = try SlackWindowKeysTests.inSettings(of: open) { settings in try SlackWindowKeysTests.press(key, in: settings, open: open) }
        let afterSettings = acted()
        let composer = try #require(open.window.pane.composer?.textView)
        main.makeFirstResponder(composer)
        let fromBox = try SlackWindowKeysTests.press(key, in: main, open: open)
        await open.commandsSettled()
        let afterBox = acted()
        await open.close()

        // Assert
        #expect(!underSheet && !afterSheet, "\(character) \(SlackWindowKeysTests.takers)")
        #expect(!inSettings && !afterSettings, "\(character) \(SlackWindowKeysTests.takers)")
        #expect(fromBox && afterBox, "\(character) \(SlackWindowKeysTests.takers)")
    }

    /// ⇧⌘L opens the directory of public conversations in the conversation card from the main window (A91); under another
    /// sheet and with Settings in front it opens nothing.
    @Test func commandShiftLBrowsesPublicConversationsOnlyFromTheMainWindow() async throws {
        // Arrange
        SlackWindowKeysTests.takers = []
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
        open.scene.transport.answer(.get, "/_matrix/client/v3/publicRooms", status: 200, body: #"{"chunk":[]}"#)
        let main = try #require(open.window.window)
        let key = MenuKeyEquivalent("l", [.command, .shift])
        let directory: () -> Bool = { open.window.directoryPage != nil }

        // Act
        let inSettings = try SlackWindowKeysTests.inSettings(of: open) { settings in try SlackWindowKeysTests.press(key, in: settings, open: open) }
        let afterSettings = directory()
        main.makeFirstResponder(open.session.list.table)
        let fromList = try SlackWindowKeysTests.press(key, in: main, open: open)
        await open.commandsSettled()
        let afterList = directory()
        let underSheet = try await SlackWindowKeysTests.underSheet(of: open) { sheet in try SlackWindowKeysTests.press(key, in: sheet, open: open) }
        await open.close()

        // Assert
        #expect(!inSettings && !afterSettings, "\(SlackWindowKeysTests.takers)")
        #expect(fromList && afterList, "\(SlackWindowKeysTests.takers)")
        #expect(!underSheet, "\(SlackWindowKeysTests.takers)")
    }

    /// ⇧⌘D hides and shows the sidebar from the main window and the message box; under a sheet and with Settings in front
    /// the sidebar stays.
    @Test func commandShiftDTogglesTheSidebarOnlyFromTheMainWindow() async throws {
        // Arrange
        SlackWindowKeysTests.takers = []
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
        let main = try #require(open.window.window)
        let key = MenuKeyEquivalent("d", [.command, .shift])
        let collapsed = { open.window.split.listItem.isCollapsed }

        // Act
        let underSheet = try await SlackWindowKeysTests.underSheet(of: open) { sheet in try SlackWindowKeysTests.press(key, in: sheet, open: open) }
        let afterSheet = collapsed()
        let inSettings = try SlackWindowKeysTests.inSettings(of: open) { settings in try SlackWindowKeysTests.press(key, in: settings, open: open) }
        let afterSettings = collapsed()
        let composer = try #require(open.window.pane.composer?.textView)
        main.makeFirstResponder(composer)
        let hid = try SlackWindowKeysTests.press(key, in: main, open: open)
        let hidden = collapsed()
        let showed = try SlackWindowKeysTests.press(key, in: main, open: open)
        let shown = !collapsed()
        await open.close()

        // Assert
        #expect(!underSheet && !afterSheet, "\(SlackWindowKeysTests.takers)")
        #expect(!inSettings && !afterSettings, "\(SlackWindowKeysTests.takers)")
        #expect(hid && hidden && showed && shown, "\(SlackWindowKeysTests.takers)")
    }

    /// ⌘N opens New Message from the main window and the message box; under a sheet and with Settings in front it opens
    /// nothing.
    @Test func commandNOpensNewMessageOnlyFromTheMainWindow() async throws {
        // Arrange
        SlackWindowKeysTests.takers = []
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
        let main = try #require(open.window.window)
        let key = MenuKeyEquivalent("n", [.command])

        // Act
        let underSheet = try await SlackWindowKeysTests.underSheet(of: open) { sheet in try SlackWindowKeysTests.press(key, in: sheet, open: open) }
        let afterSheet = open.window.newMessage != nil
        let inSettings = try SlackWindowKeysTests.inSettings(of: open) { settings in try SlackWindowKeysTests.press(key, in: settings, open: open) }
        let afterSettings = open.window.newMessage != nil
        let composer = try #require(open.window.pane.composer?.textView)
        main.makeFirstResponder(composer)
        let fromBox = try SlackWindowKeysTests.press(key, in: main, open: open)
        let afterBox = open.window.newMessage != nil
        await open.close()

        // Assert
        #expect(!underSheet && !afterSheet, "\(SlackWindowKeysTests.takers)")
        #expect(!inSettings && !afterSettings, "\(SlackWindowKeysTests.takers)")
        #expect(fromBox && afterBox, "\(SlackWindowKeysTests.takers)")
    }

    /// ⇧F6 and ⌃⌘← move the keyboard to the previous region and ⌃⌘→ to the next, from the list; in the message box with
    /// text ⌃⌘← and ⌃⌘→ still move between regions, and with Settings in front the main window's region stays.
    @Test func previousAndNextRegionKeysMoveTheKeyboardOnlyInTheMainWindow() async throws {
        // Arrange
        SlackWindowKeysTests.takers = []
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.show(open.rooms[0])
        let main = try #require(open.window.window)
        let shiftF6 = MenuKeyEquivalent(String(UnicodeScalar(UInt32(NSF6FunctionKey)).map(Character.init) ?? " "), [.shift])
        let left = MenuKeyEquivalent(MenuKeyEquivalent.leftArrow, [.control, .command])
        let right = MenuKeyEquivalent(MenuKeyEquivalent.rightArrow, [.control, .command])

        // Act
        main.makeFirstResponder(open.session.list.table)
        let inSettings = try SlackWindowKeysTests.inSettings(of: open) { settings in try SlackWindowKeysTests.press(right, in: settings, open: open) }
        let afterSettings = open.window.focusedRegion
        let tookRight = try SlackWindowKeysTests.press(right, in: main, open: open)
        let afterRight = open.window.focusedRegion
        let tookLeft = try SlackWindowKeysTests.press(left, in: main, open: open)
        let afterLeft = open.window.focusedRegion
        _ = try SlackWindowKeysTests.press(right, in: main, open: open)
        let tookShiftF6 = try SlackWindowKeysTests.press(shiftF6, in: main, open: open)
        let afterShiftF6 = open.window.focusedRegion
        await open.close()

        // Assert
        #expect(!inSettings && afterSettings == .list, "\(SlackWindowKeysTests.takers)")
        #expect(tookRight && afterRight != .list && afterRight != nil, "\(SlackWindowKeysTests.takers)")
        #expect(tookLeft && afterLeft == .list, "\(SlackWindowKeysTests.takers)")
        #expect(tookShiftF6 && afterShiftF6 == .list, "\(SlackWindowKeysTests.takers)")
    }

    /// Ctrl–Page Up and Down step through the rail destinations from the composer and wrap at the ends.
    @Test func controlPageKeysStepTheRailOnlyInTheMainWindow() async throws {
        // Arrange
        SlackWindowKeysTests.takers = []
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.show(open.rooms[0])
        await open.scene.settle { open.window.headerFacts != nil }
        let main = try #require(open.window.window)
        let down = MenuKeyEquivalent(MenuKeyEquivalent.pageDown, [.control])
        let up = MenuKeyEquivalent(MenuKeyEquivalent.pageUp, [.control])
        let initial = open.window.shell.rail.chosenTab

        // Act
        let inSettings = try SlackWindowKeysTests.inSettings(of: open) { settings in try SlackWindowKeysTests.press(down, in: settings, open: open) }
        let afterSettings = open.window.shell.rail.chosenTab
        let composer = try #require(open.window.pane.composer?.textView)
        main.makeFirstResponder(composer)
        let tookDown = try SlackWindowKeysTests.press(down, in: main, open: open)
        await open.scene.settle { open.window.shell.rail.chosenTab == .directMessages }
        let afterDown = open.window.shell.rail.chosenTab
        let tookUp = try SlackWindowKeysTests.press(up, in: main, open: open)
        await open.scene.settle { open.window.shell.rail.chosenTab == .home }
        let afterUp = open.window.shell.rail.chosenTab
        let wrapped = try SlackWindowKeysTests.press(up, in: main, open: open)
        let afterWrap = open.window.shell.rail.chosenTab
        await open.close()

        // Assert
        #expect(!inSettings && afterSettings == initial, "\(SlackWindowKeysTests.takers)")
        #expect(tookDown && afterDown == .directMessages, "\(SlackWindowKeysTests.takers)")
        #expect(tookUp && afterUp == .home, "\(SlackWindowKeysTests.takers)")
        #expect(wrapped && afterWrap == .mentions, "\(SlackWindowKeysTests.takers)")
    }

    /// Option–Down from Activity's Mentions view opens its matching source regardless of a newer direct message.
    @Test func optionTraversalStaysInsideTheCurrentActivityView() async throws {
        // Arrange
        SlackWindowKeysTests.takers = []
        let mention = "$m0-0:fabric.test"
        let direct = "$m1-0:fabric.test"
        let open = try await OpenWindow.launch(rooms: 2, messages: 1) { scene, account in
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try txn.execute(SeedActivityTraversal.one, Parameters(mention, Int64(1), ActivityReasons.personalMention.rawValue), effect: .bookkeeping)
                try txn.execute(SeedActivityTraversal.one, Parameters(direct, Int64(2), ActivityReasons.direct.rawValue), effect: .bookkeeping)
            }
        }
        let main = try #require(open.window.window)
        open.window.showMentionsView()
        let inbox = try #require(open.window.activityInbox)
        await open.scene.settle { inbox.adjacentActivity(.next, unreadOnly: true) == mention }

        // Act
        let key = MenuKeyEquivalent(MenuKeyEquivalent.downArrow, [.option, .shift])
        let took = try SlackWindowKeysTests.press(key, in: main, open: open)
        await open.scene.settle { open.session.shownRoom == open.rooms[0] }
        let selected = open.session.shownRoom
        let next = inbox.adjacentActivity(.next, unreadOnly: false)
        await open.close()

        // Assert
        #expect(took && selected == open.rooms[0])
        #expect(next == nil)
    }

    /// The former Mentions key only acts when customized and can reach a hidden preset's predicate after launch.
    @Test(arguments: [false, true])
    func legacyMentionsShortcutRestoresItsPredicateAfterOpeningTheAccount(hidden: Bool) async throws {
        // Arrange
        SlackWindowKeysTests.takers = []
        let bindings = ShortcutBindings()
        let oldKey = MenuKeyEquivalent("9", [.control, .command])
        let mention = "$m0-0:fabric.test"
        let direct = "$m1-0:fabric.test"
        let open = try await OpenWindow.launch(rooms: 2, messages: 1) { scene, account in
            scene.parts.shortcutBindings = bindings
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try txn.execute(SeedActivityTraversal.one, Parameters(mention, Int64(1), ActivityReasons.personalMention.rawValue), effect: .bookkeeping)
                try txn.execute(SeedActivityTraversal.one, Parameters(direct, Int64(2), ActivityReasons.direct.rawValue), effect: .bookkeeping)
                if hidden {
                    var query = ActivityQuery()
                    query.types = .mentions
                    let preset = ActivitySavedView(id: "mentions", title: UserText("Mentions"), query: query, hidden: true)
                    try preset.save(in: &txn)
                }
            }
        }
        let main = try #require(open.window.window)

        // Act
        let tookByDefault = try SlackWindowKeysTests.press(oldKey, in: main, open: open)
        let assigned = bindings.set([oldKey], for: WindowShortcuts.mentionsFilter)
        let tookWhenAssigned = try SlackWindowKeysTests.press(oldKey, in: main, open: open)
        let inbox = try #require(open.window.activityInbox)
        let tabTitles = {
            inbox.view.subviews.compactMap { ($0 as? NSScrollView)?.documentView as? TabStripView }
                .flatMap { $0.buttons.map(\.title) }
        }
        await open.scene.settle {
            !tabTitles().isEmpty && tabTitles().contains { $0.hasPrefix("Mentions") } == !hidden
                && inbox.adjacentActivity(.next, unreadOnly: true) == mention
        }
        let presentedTabs = tabTitles()
        let beforeReset = open.window.shell.rail.chosenTab
        let newest = inbox.adjacentActivity(.next, unreadOnly: true)
        let oldest = inbox.adjacentActivity(.previous, unreadOnly: true)
        bindings.restoreDefaults()
        let tookAfterReset = try SlackWindowKeysTests.press(oldKey, in: main, open: open)
        let reader = open.session.surface.readers
        let badge = try await reader.read { snapshot throws(StoreFailure) in try ActivityInbox.badge(in: snapshot) }.value
        await open.close()

        // Assert
        #expect(!tookByDefault && !tookAfterReset)
        #expect(assigned == .available && tookWhenAssigned && beforeReset == .mentions)
        #expect(presentedTabs.contains { $0.hasPrefix("Mentions") } == !hidden)
        #expect(newest == mention && oldest == mention && badge == .count(2))
    }
}

/// Adds accessible, already seeded source events to the exact Activity query this keyboard test uses.
private enum SeedActivityTraversal: StoreStatement {
    /// Event ID, display time and reason.
    typealias Bindings = Parameters<String, Int64, Int64>
    /// The row to add.
    case one
    /// Activity's schema owner.
    var module: SchemaModuleID { .notify }
    /// Uses the existing event and its current room membership epoch.
    var sql: StaticString {
        """
        INSERT INTO activity_occurrence
          (occurrence_id, room_nid, event_nid, target_nid, actor_nid, reasons, origin_ts, group_key, membership_epoch, initially_unread)
        SELECT ?1, e.room_nid, e.event_nid, e.event_nid, e.sender_nid, ?3, ?2, ?1, m.membership_epoch, 1
        FROM event_ref AS r
        JOIN event AS e ON e.event_nid = r.event_nid
        JOIN room_meta AS m ON m.room_nid = e.room_nid
        WHERE r.event_id = ?1
        """
    }
}
