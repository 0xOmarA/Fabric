import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A click on a Threads tab card takes the person to the message (the owner's report of 2026-11-18: "if I click on one
/// of the messages it doesn't take me to that message or the thread"; DESIGN.md C54). Each click is posted to the copy's
/// own window and the test reads where the window went: a click on a root's words opens its thread in the thread panel;
/// a click on a reply, on its row beside the words, opens the thread there with that reply in it; a click on a message's time shows
/// the Messages tab at the message, flashed. A selection drag on the words and a click on a link open nothing.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadsTabClickCompositionTests {
    @Test func aClickOnARootsWordsOpensItsThread() async throws {
        // Arrange
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let older = ThreadsTabCardsCompositionTests.older
        let row = try Self.rowView(of: older, in: list)
        let window = try #require(open.window.window)

        // Act
        try Self.click(at: row.wordsView.convert(NSPoint(x: 8, y: row.wordsView.bounds.midY), to: nil), in: window, on: row.wordsView, tableLoop: false)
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

    /// The click lands on the empty end of the reply's name line, above its words: the row's own area, which the table
    /// takes.
    @Test func aClickOnAReplyOpensItsThreadAtTheReply() async throws {
        // Arrange
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let older = ThreadsTabCardsCompositionTests.older
        let reply = try EventId("$older-2:fabric.test")
        let row = try Self.rowView(of: reply, in: list)
        let window = try #require(open.window.window)
        let words = row.wordsView.convert(row.wordsView.bounds, to: row)
        let nameLine = row.isFlipped ? words.minY - 8 : words.maxY + 8
        let beside = row.convert(NSPoint(x: row.bounds.maxX - 30, y: nameLine), to: nil)

        // Act
        try Self.click(at: beside, in: window, on: row, tableLoop: true)
        await open.scene.settle { Self.threadOpen(older, in: open) && Self.chosenInPanel(open) == reply }
        let opened = Self.threadOpen(older, in: open)
        let chosen = Self.chosenInPanel(open)
        await open.close()

        // Assert
        #expect(opened)
        #expect(chosen == reply, "the panel brought \(String(describing: chosen)) into view, not the clicked reply")
    }

    @Test func aClickOnATimeGoesToTheMessageInTheConversation() async throws {
        // Arrange
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let older = ThreadsTabCardsCompositionTests.older
        let row = try Self.rowView(of: older, in: list)
        let window = try #require(open.window.window)
        let time = row.timeLink
        let linked = time.onClick != nil && !time.isHidden

        // Act
        try Self.click(at: Self.middle(of: time), in: window, on: time, tableLoop: false)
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
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let older = ThreadsTabCardsCompositionTests.older
        let reply = try EventId("$older-2:fabric.test")
        let row = try Self.rowView(of: reply, in: list)

        // Act
        let pressed = row.accessibilityPerformPress()
        let openDuringThePress = Self.threadOpen(older, in: open)
        await open.scene.settle { Self.threadOpen(older, in: open) && Self.chosenInPanel(open) == reply }
        let opened = Self.threadOpen(older, in: open)
        let chosen = Self.chosenInPanel(open)
        await open.close()

        // Assert
        #expect(pressed)
        #expect(!openDuringThePress, "the press changed the window while its call waited for its answer (AXError -25200)")
        #expect(opened)
        #expect(chosen == reply)
    }

    @Test func aSelectionDragAndALinkClickOpenNothing() async throws {
        // Arrange
        let open = try await ThreadsTabCardsCompositionTests.launch()
        let list = try await ThreadsTabCardsCompositionTests.showThreadsTab(open)
        let older = ThreadsTabCardsCompositionTests.older
        let window = try #require(open.window.window)
        open.scene.transport.answer(.get, ThreadsTabCardsCompositionTests.syncPath, status: 200, body: Self.linkReplySync)
        let link = try EventId("$older-link:fabric.test")
        await open.scene.settle { list.rows.contains { $0.item?.id == .item(.event(link)) } }
        _ = await open.scene.rest()
        let root = try Self.rowView(of: older, in: list)
        let linkRow = try Self.rowView(of: link, in: list)
        let words = root.wordsView
        let start = words.convert(NSPoint(x: 4, y: words.bounds.midY), to: nil)
        let end = words.convert(NSPoint(x: min(words.bounds.width - 4, 80), y: words.bounds.midY), to: nil)
        let onLink = linkRow.wordsView.convert(NSPoint(x: 24, y: linkRow.wordsView.bounds.midY), to: nil)

        // Act
        try Self.drag(from: start, to: end, in: window, on: words)
        _ = await open.scene.rest()
        let openedByDrag = Self.threadOpen(older, in: open)
        try Self.click(at: onLink, in: window, on: linkRow.wordsView, tableLoop: false)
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

    /// The message the thread panel brought into view and chose (Show Original's row), if any.
    static func chosenInPanel(_ open: OpenWindow) -> EventId? {
        let timeline = open.window.threadCard.timeline
        let row = timeline.table.selectedRow
        let ids = timeline.displayed.map(\.id)
        guard ids.indices.contains(row), case .item(.event(let event)) = ids[row] else {
            return nil
        }
        return event
    }

    /// Whether the thread panel shows the thread of `root`.
    static func threadOpen(_ root: EventId, in open: OpenWindow) -> Bool {
        open.window.inspector.content == .thread(open.rooms[0], root: root) && open.window.split.isRightCardShown
    }

    /// A left click at `point` (window coordinates) posted to `window`, meant for `target`: it is sent only when the window
    /// hits `target` (or a view inside it) there, so a click that would land elsewhere (a row not laid out where the test
    /// thought, among the forty windows of a whole run) records an issue and sends nothing, never pressing another control.
    /// Where `target` tracks the press in a loop of its own (a card row: the table's), the release is queued first, as
    /// the person's would be, and any release the loop left is taken back; over words or a time both halves are sent.
    static func click(at point: NSPoint, in window: NSWindow, on target: NSView, tableLoop: Bool) throws {
        try requireHit(target, at: point, in: window)
        let down = try mouse(.leftMouseDown, at: point, in: window)
        let up = try mouse(.leftMouseUp, at: point, in: window)
        if tableLoop {
            window.postEvent(up, atStart: false)
            window.sendEvent(down)
            NSApp.discardEvents(matching: .leftMouseUp, before: nil)
        } else {
            window.sendEvent(down)
            window.sendEvent(up)
        }
    }

    /// A left drag from `start` to `end` (window coordinates) posted to `window`, on `target`'s words.
    static func drag(from start: NSPoint, to end: NSPoint, in window: NSWindow, on target: NSView) throws {
        try requireHit(target, at: start, in: window)
        window.sendEvent(try mouse(.leftMouseDown, at: start, in: window))
        window.sendEvent(try mouse(.leftMouseDragged, at: end, in: window))
        window.sendEvent(try mouse(.leftMouseUp, at: end, in: window))
    }

    /// Fails the test, sending nothing, unless `window` hits `target` or a view inside it at `point`.
    static func requireHit(_ target: NSView, at point: NSPoint, in window: NSWindow) throws {
        let hit = window.contentView.flatMap { content in content.hitTest(content.convert(point, from: nil)) }
        try #require(hit.map { $0 === target || $0.isDescendant(of: target) } == true, "the window hits \(String(describing: hit)) at \(point), not \(target)")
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
