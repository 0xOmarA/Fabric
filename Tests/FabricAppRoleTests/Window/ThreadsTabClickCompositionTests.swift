import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPlatform
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A click on a Threads tab card takes the person to the message (the owner's report of 2026-11-18: "if I click on one
/// of the messages it doesn't take me to that message or the thread"; DESIGN.md C54). Each click is sent to the view hit in the copy's
/// own window and the test reads where the window went: a click on a root's words opens its thread in the thread panel;
/// a click on a reply, on its row beside the words, opens the thread there with that reply in it; a click on a message's time shows
/// the Messages tab at the message, flashed. A selection drag on the words and a click on a link open nothing.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadsTabClickCompositionTests {
    /// A click on a root's words opens its thread beside the Threads tab.
    @Test func aClickOnARootsWordsOpensItsThread() async throws {
        // Arrange
        let open = try await ThreadsTabCardsCompositionTests.launch(seedingThreadOrder: true)
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let older = ThreadsTabCardsCompositionTests.older
        let row = try Self.rowView(of: older, in: list)
        let window = try #require(open.window.window)

        // Act
        try await Self.click(
            at: { row.wordsView.convert(NSPoint(x: 8, y: row.wordsView.bounds.midY), to: nil) }, in: window, on: row.wordsView, open: open)
        await open.scene.settle { Self.threadOpen(older, in: open) }
        let opened = Self.threadOpen(older, in: open)
        let shown = open.window.threadCard.timeline.displayed.contains { $0.id == .item(.event(older)) }
        let tab = open.window.shownTab
        await open.close()

        // Assert
        #expect(opened)
        #expect(shown)
        #expect(tab == .threads)
    }

    /// A click on the reply's leading padding reaches the table and opens the reply in its thread.
    @Test func aClickOnAReplyOpensItsThreadAtTheReply() async throws {
        // Arrange
        let open = try await ThreadsTabCardsCompositionTests.launch(seedingThreadOrder: true)
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let older = ThreadsTabCardsCompositionTests.older
        let reply = try EventId("$older-2:fabric.test")
        let row = try Self.rowView(of: reply, in: list)
        let window = try #require(open.window.window)
        let beside = { row.convert(NSPoint(x: row.bounds.minX + 2, y: row.bounds.midY), to: nil) }

        // Act
        try await Self.click(at: beside, in: window, on: row, open: open)
        await open.scene.settle { Self.threadOpen(older, in: open) && Self.chosenInPanel(open) == reply }
        let opened = Self.threadOpen(older, in: open)
        let chosen = Self.chosenInPanel(open)
        await open.close()

        // Assert
        #expect(opened)
        #expect(chosen == reply, "the panel brought \(String(describing: chosen)) into view, not the clicked reply")
    }

    /// A root's time opens and flashes the message in the conversation.
    @Test func aClickOnATimeGoesToTheMessageInTheConversation() async throws {
        // Arrange
        let open = try await ThreadsTabCardsCompositionTests.launch(seedingThreadOrder: true)
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let older = ThreadsTabCardsCompositionTests.older
        let row = try Self.rowView(of: older, in: list)
        let window = try #require(open.window.window)
        let time = row.timeLink
        let linked = time.onActivate != nil && !time.isHidden

        // Act
        try await Self.click(at: { Self.middle(of: time) }, in: window, on: time, open: open)
        await open.scene.settle {
            open.window.shownTab == .messages && open.window.timeline.searchJump?.event == older
                && open.window.timeline.displayed.contains { $0.id == .item(.event(older)) }
        }
        let tab = open.window.shownTab
        let jumped = open.window.timeline.searchJump?.event
        let panelOpened = Self.threadOpen(older, in: open)
        await open.close()

        // Assert
        #expect(linked)
        #expect(tab == .messages)
        #expect(jumped == older)
        #expect(!panelOpened)
    }

    /// VoiceOver's press on a card's reply opens its thread with that reply in view, as a click does, once the press has
    /// been answered.
    @Test func voiceOverPressOnACardMessageOpensItsThread() async throws {
        // Arrange
        let open = try await ThreadsTabCardsCompositionTests.launch(seedingThreadOrder: true)
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let older = ThreadsTabCardsCompositionTests.older
        let reply = try EventId("$older-2:fabric.test")
        let row = try Self.rowView(of: reply, in: list)

        // Act
        let client = row.messageElement.flatMap { AccessibilityElement($0) }
        let actions = client?.actions ?? []
        let pressed = actions.contains("AXPress") && client?.perform("AXPress") == true
        let openDuringThePress = Self.threadOpen(older, in: open)
        if pressed {
            await open.scene.settle { Self.threadOpen(older, in: open) && Self.chosenInPanel(open) == reply }
        }
        let opened = Self.threadOpen(older, in: open)
        let chosen = Self.chosenInPanel(open)
        await open.close()

        // Assert
        #expect(actions.contains("AXPress"), "the message cell's actions: \(actions)")
        #expect(pressed)
        #expect(!openDuringThePress, "the press changed the window while its call waited for its answer (AXError -25200)")
        #expect(opened)
        #expect(chosen == reply)
    }

    /// VoiceOver reaches the reply's time as a separate link and goes to that reply from the Messages tab.
    @Test func voiceOverPressOnAReplyTimeGoesToTheMessage() async throws {
        // Arrange
        let open = try await ThreadsTabCardsCompositionTests.launch(seedingThreadOrder: true)
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let older = ThreadsTabCardsCompositionTests.older
        let reply = try EventId("$older-2:fabric.test")
        let row = try Self.rowView(of: reply, in: list)
        let message = row.messageElement.flatMap { AccessibilityElement($0) }
        let time = message?.children.first { $0.object === row.timeLink }

        // Act
        let actions = time?.actions ?? []
        let pressed = actions.contains("AXPress") && time?.perform("AXPress") == true
        let duringPress = open.window.shownTab
        if pressed {
            await open.scene.settle { open.window.shownTab == .messages && Self.threadOpen(older, in: open) && Self.chosenInPanel(open) == reply }
        }
        let tab = open.window.shownTab
        let shown = Self.chosenInPanel(open)
        await open.close()

        // Assert
        #expect(time?.role == "AXLink")
        #expect(time?.label.isEmpty == false)
        #expect(actions.contains("AXPress"))
        #expect(pressed)
        #expect(duringPress == .threads)
        #expect(tab == .messages)
        #expect(shown == reply)
    }

    /// A text selection or a press on a link leaves the Threads tab in place.
    @Test func aSelectionDragAndALinkClickOpenNothing() async throws {
        // Arrange
        let open = try await ThreadsTabCardsCompositionTests.launch(seedingThreadOrder: true)
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let older = ThreadsTabCardsCompositionTests.older
        let window = try #require(open.window.window)
        open.scene.transport.answer(.get, ThreadsTabCardsCompositionTests.syncPath, status: 200, body: Self.linkReplySync)
        let link = try EventId("$older-link:fabric.test")
        await open.scene.settle { list.rows.contains { $0.item?.id == .item(.event(link)) } }
        _ = await open.scene.rest()
        let root = try Self.rowView(of: older, in: list)
        let words = root.wordsView
        let start = { words.convert(NSPoint(x: 4, y: words.bounds.midY), to: nil) }
        let end = { words.convert(NSPoint(x: min(words.bounds.width - 4, 80), y: words.bounds.midY), to: nil) }

        // Act
        try await Self.drag(from: start, to: end, in: window, on: words, open: open)
        _ = await open.scene.rest()
        let openedByDrag = Self.threadOpen(older, in: open)
        let linkRow = try Self.rowView(of: link, in: list)
        let onLink = { linkRow.wordsView.convert(NSPoint(x: 24, y: linkRow.wordsView.bounds.midY), to: nil) }
        try await Self.click(at: onLink, in: window, on: linkRow.wordsView, open: open)
        _ = await open.scene.rest()
        let openedByLink = Self.threadOpen(older, in: open)
        let tab = open.window.shownTab
        await open.close()

        // Assert
        #expect(!openedByDrag)
        #expect(!openedByLink)
        #expect(tab == .threads)
    }

    /// The card row view of `event`.
    static func rowView(of event: EventId, in list: ThreadListViewController) throws -> TimelineRowView {
        list.view.layoutSubtreeIfNeeded()
        let index = try #require(list.rows.firstIndex { $0.item?.id == .item(.event(event)) })
        list.table.scrollRowToVisible(index)
        list.view.layoutSubtreeIfNeeded()
        let view = try #require(list.table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView, "row \(index) is not on screen")
        view.layoutSubtreeIfNeeded()
        return view
    }

    /// The middle of `view`, in window coordinates.
    static func middle(of view: NSView) -> NSPoint {
        view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    /// The message the thread panel brought into view and chose (Show Original's), if any.
    static func chosenInPanel(_ open: OpenWindow) -> EventId? {
        open.window.threadCard.timeline.originalShown
    }

    /// Whether the thread panel shows the thread of `root`.
    static func threadOpen(_ root: EventId, in open: OpenWindow) -> Bool {
        open.window.inspector.content == .thread(open.rooms[0], root: root) && open.window.split.isRightCardShown
    }

    /// Sends a press and release to the view AppKit hits, using only this test's window coordinates.
    static func click(at aim: @escaping () -> NSPoint, in window: NSWindow, on target: NSView, open: OpenWindow) async throws {
        let (point, hit) = try await aimed(aim, at: target, in: window, open: open)
        hit.mouseDown(with: try mouse(.leftMouseDown, at: point, in: window))
        hit.mouseUp(with: try mouse(.leftMouseUp, at: point, in: window))
    }

    /// Sends a drag to the view AppKit hits at its start.
    static func drag(from startAim: @escaping () -> NSPoint, to endAim: () -> NSPoint, in window: NSWindow, on target: NSView, open: OpenWindow) async throws {
        let (start, hit) = try await aimed(startAim, at: target, in: window, open: open)
        let end = endAim()
        hit.mouseDown(with: try mouse(.leftMouseDown, at: start, in: window))
        hit.mouseDragged(with: try mouse(.leftMouseDragged, at: end, in: window))
        hit.mouseUp(with: try mouse(.leftMouseUp, at: end, in: window))
    }

    /// The point `aim` gives once the window, laid out as it stands, hits `target` (or a view inside it) there: in a run
    /// of many windows a row's place moves until its table is laid out again, so the aim is taken again after each
    /// layout until it holds. Fails the test, sending nothing, when it never does.
    static func aimed(_ aim: @escaping () -> NSPoint, at target: NSView, in window: NSWindow, open: OpenWindow) async throws -> (NSPoint, NSView) {
        await open.scene.settle {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            return hits(target, at: aim(), in: window)
        }
        let point = aim()
        let hit = window.contentView?.hitTest(point)
        let hitType = hit.map { String(describing: type(of: $0)) } ?? "nothing"
        try #require(hits(target, at: point, in: window), "the window hits \(hitType) at \(point), expected \(type(of: target))")
        return (point, try #require(hit))
    }

    /// Whether `window` hits `target` or a view inside it at `point` (window coordinates).
    static func hits(_ target: NSView, at point: NSPoint, in window: NSWindow) -> Bool {
        let hit = window.contentView?.hitTest(point)
        return hit.map { $0 === target || $0.isDescendant(of: target) } == true
    }

    /// A mouse event of `type` at `point` in `window`.
    static func mouse(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) throws -> NSEvent {
        try #require(
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
    }

    /// A `/sync` bringing a reply to the older thread that is a link alone.
    static let linkReplySync = #"""
        {"next_batch":"s-link","rooms":{"join":{"!room0:fabric.test":{"timeline":{"events":[{"event_id":"$older-link:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000400000,"content":{"msgtype":"m.text","body":"https://example.org/a-long-link-to-click-on","m.relates_to":{"rel_type":"m.thread","event_id":"$older:fabric.test","is_falling_back":true,"m.in_reply_to":{"event_id":"$older:fabric.test"}}}}],"limited":false}}}}}
        """#
}
