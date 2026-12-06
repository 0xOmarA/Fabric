import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// A message's menu belongs to the conversation it was opened in (lifetimes audit L1, grade A): in the real window, a
/// menu card opened on a message of the first room is gone once the window leaves that room (another conversation, the
/// other account, the window closing), and an item of it chosen late, after another room took the transcript's place
/// (the audit's order: the item kept and performed afterwards), acts on nothing: the server receives no pin and no
/// redaction for either room.
@MainActor
@Suite(.scratchDirectory)
struct MenuClosesWithItsRoomCompositionTests {
    /// The account at Admin in both rooms, so the menu offers Pin and Delete on Alice's message.
    static let admin = SceneState(type: "m.room.power_levels", content: #"{"users":{"\#(AppScene.me.rawValue)":100,"\#(AppScene.alice.rawValue)":50}}"#)

    /// The ways a window leaves the conversation a menu was opened in.
    enum Leaving: CaseIterable, CustomStringConvertible {
        /// Another conversation shows (⌃Tab, ⌘1 to 9, a notification banner).
        case anotherConversation
        /// The window switches to the other account.
        case anotherAccount
        /// The window closes.
        case windowCloses

        var description: String {
            switch self {
            case .anotherConversation: "another conversation"
            case .anotherAccount: "another account"
            case .windowCloses: "the window closes"
            }
        }
    }

    /// The window over two rooms where the account is Admin, each with Alice's message, and a second account signed in.
    static func launch() async throws -> OpenWindow {
        try await OpenWindow.launch(rooms: 2, messages: 1, state: [0: [Self.admin], 1: [Self.admin]]) { scene, _ in
            let second = try await scene.signInSecondAccount()
            try await scene.join([SceneRoom(room: try RoomId("!other:fabric.test"), name: "Other")], in: second.key)
        }
    }

    /// Shows the first room and opens the message menu of its message as a secondary click does; the card shown.
    static func openMenuInFirstRoom(_ open: OpenWindow) async throws -> MenuCard {
        try await open.showRoomWithRows(open.rooms[0])
        let timeline = open.window.timeline
        let index = try #require(timeline.displayed.firstIndex { if case .message = $0.content { true } else { false } }, "no message in the first room")
        let row = try #require(timeline.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView)
        let point = row.convert(NSPoint(x: TimelineRowMetrics.textLeading, y: 4), to: nil)
        #expect(timeline.openMessageMenu(of: row, at: point), "no menu opened")
        return try #require(MenuCard.showing(in: open.window.window))
    }

    /// Leaves the first room `way`.
    static func leave(_ open: OpenWindow, _ way: Leaving) async throws {
        switch way {
        case .anotherConversation:
            try await open.showRoomWithRows(open.rooms[1])
        case .anotherAccount:
            try await WindowAccountSwitchTests.choose(AppScene.secondAccount, in: open)
        case .windowCloses:
            open.window.window?.close()
        }
    }

    /// The menu card opened on a message of the first room is gone, and no card shows, once the window left that room.
    @Test(arguments: Leaving.allCases)
    func aMessagesMenuClosesWhenTheWindowLeavesItsConversation(way: Leaving) async throws {
        // Arrange
        let open = try await Self.launch()
        let window = try #require(open.window.window)
        let card = try await Self.openMenuInFirstRoom(open)

        // Act
        try await Self.leave(open, way)
        let shown = (card.isShown, MenuCard.showing(in: window) != nil, window.contentView?.subviews.contains { $0 === card.view } == true)
        await open.close()

        // Assert
        #expect(shown == (false, false, false), "\(way): shown \(shown.0), registered \(shown.1), in the window \(shown.2)")
    }

    /// Ways the window moves on from a card opened outside the transcript, as the message box's +.
    enum Moving: CaseIterable, CustomStringConvertible {
        /// Another conversation shows.
        case anotherConversation
        /// The right pane shows something else.
        case rightPane

        var description: String {
            switch self {
            case .anotherConversation: "another conversation"
            case .rightPane: "the right pane"
            }
        }
    }

    /// A card opened from a view of the window that is not the transcript closes on navigation, as Slack's menus do.
    @Test(arguments: Moving.allCases)
    func aCardOpenedOutsideTheTranscriptClosesOnNavigation(way: Moving) async throws {
        // Arrange
        let open = try await Self.launch()
        let window = try #require(open.window.window)
        try await open.showRoomWithRows(open.rooms[0])
        let content = try #require(window.contentView)
        let anchor = NSView(frame: CGRect(x: 400, y: 100, width: 28, height: 28))
        content.addSubview(anchor)
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Photos…", action: Selector(("chooseSample:")), keyEquivalent: ""))
        let card = try #require(MenuCard.show(menu, from: anchor))

        // Act
        switch way {
        case .anotherConversation: try await open.showRoomWithRows(open.rooms[1])
        case .rightPane:
            open.window.showRoomInfo()
            await open.scene.settle { open.window.inspector.content == .roomInfo(open.rooms[0]) }
        }
        let shown = (card.isShown, MenuCard.showing(in: window) != nil)
        await open.close()

        // Assert
        #expect(shown == (false, false), "\(way): \(shown)")
    }

    /// Pin and Delete kept from the first room's menus (the card's, whose items the row view takes, and the timeline's
    /// own, which the thread card's ⋯ opens and whose items outlive the room, the audit's order) and performed after the
    /// second room took the transcript's place act on nothing: no pinned list and no redaction reach the server, for
    /// either room, and no confirmation opens.
    @Test func anItemChosenLateInAnotherConversationSendsNothing() async throws {
        // Arrange
        let open = try await Self.launch()
        let card = try await Self.openMenuInFirstRoom(open)
        let timeline = open.window.timeline
        let message = try #require(timeline.displayed.first { if case .message = $0.content { true } else { false } }).id
        let menus = [card.view.cardMenu, try #require(timeline.messageMenu(of: message))]
        let chosen = try menus.map { menu in
            (
                menu, try #require(menu.items.firstIndex { $0.title == L10n.messageMenuPin() }, "no Pin in \(menu.items.map(\.title))"),
                try #require(menu.items.firstIndex { $0.title == L10n.messageMenuDelete() }, "no Delete in \(menu.items.map(\.title))")
            )
        }
        let transport = open.scene.transport

        // Act
        try await open.showRoomWithRows(open.rooms[1])
        await open.scene.settled {
            for (menu, pin, delete) in chosen {
                menu.performActionForItem(at: pin)
                menu.performActionForItem(at: delete)
            }
        }
        await open.commandsSettled()
        _ = await open.scene.rest()
        let writes = open.rooms.flatMap { room in
            ["state/m.room.pinned_events", "redact/"].compactMap { transport.writeStarted(under: "/_matrix/client/v3/rooms/\(room.rawValue)/\($0)")?.path }
        }
        let sheet = open.window.window?.attachedSheet
        await open.close()

        // Assert
        #expect(writes.isEmpty, "sent: \(writes)")
        #expect(sheet == nil, "a confirmation opened: \(String(describing: sheet))")
    }
}
