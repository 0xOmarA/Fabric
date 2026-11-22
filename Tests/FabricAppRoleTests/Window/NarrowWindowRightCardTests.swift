import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// What the person asked for shows at every window width, through the production composition (DESIGN.md 3.3.3): Reply
/// in Thread, a thread in the Threads tab and View Profile open the right card beside the conversation while the window
/// holds both at their minimums (400 and 320 pt), and in the conversation card's place below that, as Slack's narrow
/// window shows a thread; the card's close (Escape) brings the conversation back. A person's name opens the profile card
/// at every width. Each width from 1440 pt down to the window's minimum, 10 pt apart, is pressed anew.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct NarrowWindowRightCardTests {
    /// The thread's root.
    nonisolated static let root = ThreadCardCompositionTests.root

    /// Thread replaces the conversation at the exact minimum without changing its outer window.
    /// The narrower transcript forms its rows again for the new width before the root can be selected.
    @Test(arguments: [false, true])
    func openingAndClosingThreadKeepsTheMinimumWindow(dark: Bool) async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch()
        try await open.showRoomWithRows(try #require(open.rooms.first))
        let controller = open.window
        await open.scene.settle { controller.timeline.displayed.contains { $0.id == .item(.event(Self.root)) } }
        let window = try #require(controller.window)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.setContentSize(NSSize(width: 472, height: 480))
        window.layoutIfNeeded()
        await open.scene.settle { controller.timeline.displayed.contains { $0.id == .item(.event(Self.root)) } }
        let before = window.frame
        let split = controller.split
        let list = controller.shell.listPane.view
        let geometry = {
            "window \(split.windowWidth), split \(split.splitView.bounds.width), list \(list.frame) visible \(list.visibleRect), collapse \(split.listCollapse)"
        }
        let beforeLayout = geometry()
        var resizes: [NSRect] = []
        let observation = NotificationObservation(center: .default, names: [NSWindow.didResizeNotification], object: window, delivery: .duringPost) {
            resizes.append(window.frame)
        }

        // Act
        let root = try #require(
            controller.timeline.displayed.firstIndex { $0.id == .item(.event(Self.root)) },
            "\(controller.timeline.displayed.map(\.id)) in \(String(describing: controller.timeline.model?.room)), shown \(String(describing: open.session.shownRoom))")
        controller.timeline.table.selectRowIndexes(IndexSet(integer: root), byExtendingSelection: false)
        await open.scene.settled { controller.perform(.replyInThread) }
        await open.scene.settle { ThreadCardCompositionTests.cardIsOpen(open) }
        window.layoutIfNeeded()
        controller.shell.rightCard.view.layoutSubtreeIfNeeded()
        let during = window.frame
        let contentDuring = window.contentView?.frame.width ?? 0
        let parts = (
            card: controller.split.rightCardStacked, conversation: controller.split.conversationItem.isCollapsed,
            list: controller.split.listItem.isCollapsed)
        let stacked = parts.card && parts.conversation && parts.list
        let cardWidth = controller.shell.rightCard.card.frame.width
        let openLayout = geometry()
        controller.closeThread()
        await open.scene.settle { !controller.split.isRightCardShown }
        window.layoutIfNeeded()
        let after = window.frame
        let closedLayout = geometry()
        let home = !controller.split.conversationItem.isCollapsed && controller.split.listItem.isCollapsed
        let reported = resizes
        withExtendedLifetime(observation) {}
        await open.close()

        // Assert
        #expect(before.size == CGSize(width: 472, height: 480))
        #expect(during == before && after == before)
        #expect(contentDuring == before.width, "content view \(contentDuring) pt wide in a \(before.width) pt window")
        #expect(reported.allSatisfy { $0 == before }, "resize notifications: \(reported)")
        #expect(stacked && abs(cardWidth - 400) < 1 && home, "stacked card, conversation and list collapsed: \(parts), card width \(cardWidth)")
    }

    /// Leaving a stacked profile for an invite keeps the same window and shows the invitation inside it.
    @Test(arguments: [false, true])
    func selectingAnInvitationAfterAProfileKeepsTheWindow(dark: Bool) async throws {
        // Arrange
        let invite = try RoomId("!invited:example.org")
        let open = try await OpenWindow.launch(rooms: 1, messages: 1) { scene, account in
            try await scene.invite(to: invite, name: "Invitation", in: account.key)
        }
        try await open.showRoomWithRows(try #require(open.rooms.first))
        let controller = open.window
        let window = try #require(controller.window)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.setContentSize(NSSize(width: 1680, height: 1050))
        window.layoutIfNeeded()
        controller.showProfileCard(of: AppScene.alice, in: open.session, at: CGPoint(x: 420, y: 300))
        await open.commandsSettled()
        try #require(controller.details.card).press(.viewProfile)
        await open.scene.settle { controller.details.panel != nil && controller.split.isRightCardShown }
        window.setContentSize(NSSize(width: 760, height: 480))
        window.layoutIfNeeded()
        let before = window.frame
        let startedStacked = controller.split.rightCardStacked
        var resizes: [NSRect] = []
        let observation = NotificationObservation(center: .default, names: [NSWindow.didResizeNotification], object: window, delivery: .duringPost) {
            resizes.append(window.frame)
        }

        // Act
        await open.scene.settled { open.session.open(invite, origin: .pointer) }
        await open.scene.settle { controller.header.content?.conversation == invite.rawValue && !controller.split.isRightCardShown }
        window.layoutIfNeeded()
        let after = window.frame
        let invitationIsShown = open.session.shownRoom == invite && !controller.split.conversationItem.isCollapsed
        let reported = resizes
        withExtendedLifetime(observation) {}
        await open.close()

        // Assert
        #expect(before.size == CGSize(width: 760, height: 480) && startedStacked)
        #expect(after == before)
        #expect(reported.allSatisfy { $0 == before }, "resize notifications: \(reported)")
        #expect(invitationIsShown)
    }

    /// Reply in Thread on the selected root shows the thread at every width.
    @Test func replyInThreadShowsTheThreadAtEveryWidth() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch()
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window

        // Act
        let faults = try await Self.everyWidth(open, what: "the thread", shown: { ThreadCardCompositionTests.cardIsOpen(open) }) {
            let row = try #require(window.timeline.displayed.firstIndex { $0.id == .item(.event(Self.root)) })
            window.timeline.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            await open.scene.settled { window.perform(.replyInThread) }
        }
        await open.close()

        // Assert
        #expect(faults == [])
    }

    /// A thread chosen in the Threads tab shows at every width.
    @Test func threadsTabThreadShowsAtEveryWidth() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch()
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        window.perform(.threads)
        let list = try #require(window.threadsTab)
        await open.scene.settle { list.displayed.contains { $0.id == Self.root } }

        // Act
        let faults = try await Self.everyWidth(open, what: "the thread", shown: { ThreadCardCompositionTests.cardIsOpen(open) }) {
            let index = try #require(list.displayed.firstIndex { $0.id == Self.root })
            list.table.deselectAll(nil)
            await open.scene.settled { list.openThread(list.displayed[index].id) }
        }
        await open.close()

        // Assert
        #expect(faults == [])
    }

    /// View Profile on Alice's profile card shows her person page at every width.
    @Test func viewProfileShowsThePersonAtEveryWidth() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let shown = { window.details.panel?.content.userID == AppScene.alice.rawValue && window.split.isRightCardShown }

        // Act
        let faults = try await Self.everyWidth(open, what: "Alice's profile", shown: shown) {
            window.showProfileCard(of: AppScene.alice, in: open.session, at: CGPoint(x: 200, y: 300))
            await open.commandsSettled()
            window.details.card?.press(.viewProfile)
            await open.commandsSettled()
        }
        await open.close()

        // Assert
        #expect(faults == [])
    }

    /// A click on Alice's name opens her profile card at every width.
    @Test func aPersonsNameOpensTheProfileCardAtEveryWidth() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let nsWindow = try #require(window.window)

        // Act
        var faults: [String] = []
        for width in Self.widths(of: nsWindow) {
            Self.resize(nsWindow, to: width)
            window.showProfileCard(of: AppScene.alice, in: open.session, at: CGPoint(x: 200, y: 300))
            await open.commandsSettled()
            if window.details.card?.content.userID != AppScene.alice.rawValue {
                faults.append("\(Int(width)): no profile card")
            }
            window.closeProfileCard()
            await open.commandsSettled()
        }
        await open.close()

        // Assert
        #expect(faults == [])
    }

    /// The window's widths from 1440 pt down to its minimum, 10 pt apart.
    static func widths(of window: NSWindow) -> [CGFloat] {
        Array(stride(from: 1440, through: window.contentMinSize.width, by: -10))
    }

    /// Sets the window's content `width` wide and lays it out.
    static func resize(_ window: NSWindow, to width: CGFloat) {
        window.setContentSize(NSSize(width: width, height: 900))
        window.layoutIfNeeded()
    }

    /// At each width: `press`, then require `shown` and a right card that shows: beside a conversation card of at least
    /// 400 pt, or in the conversation card's place at least 400 pt wide; then Escape in the card
    /// closes it and the conversation card is back. Returns what failed, by width.
    static func everyWidth(_ open: OpenWindow, what: String, shown: () -> Bool, press: () async throws -> Void) async throws -> [String] {
        let window = open.window
        let nsWindow = try #require(window.window)
        let split = window.split
        split.preferredRightCardWidth = 760
        var faults: [String] = []
        for width in widths(of: nsWindow) {
            resize(nsWindow, to: width)
            try await press()
            await open.scene.settle { shown() }
            nsWindow.layoutIfNeeded()
            // The card itself: its item also holds the trailing gutter after it (DESIGN.md 3.3.1).
            let card = window.shell.rightCard.card.frame
            let conversation = split.conversationItem.viewController.view.frame.width
            let at = "\(Int(width))"
            if !shown() {
                faults.append("\(at): \(what) did not show")
            } else if split.rightCardItem.isCollapsed || card.width < 320 - 0.5 {
                faults.append("\(at): the right card is \(card.width) wide")
            } else if split.rightCardStacked {
                if !split.conversationItem.isCollapsed || card.width < 400 - 0.5 {
                    faults.append("\(at): stacked, the right card is \(card.width) wide beside a conversation of \(conversation)")
                }
            } else if conversation < 400 - 0.5 {
                faults.append("\(at): beside, the conversation is \(conversation) and the right card \(card.width) wide")
            }
            _ = window.sideCard.body.view.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil)
            await open.scene.settle { !split.isRightCardShown }
            nsWindow.layoutIfNeeded()
            if split.isRightCardShown || split.conversationItem.isCollapsed || split.conversationItem.viewController.view.frame.width < 400 - 0.5 {
                faults.append("\(at): closing \(what) did not bring the conversation back")
            }
        }
        return faults
    }
}
