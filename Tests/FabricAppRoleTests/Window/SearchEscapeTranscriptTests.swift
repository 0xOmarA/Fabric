import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Testing

/// Leaving search after a result was opened beside the results (A122, the critics' real-window report of 2026-11-22):
/// the conversation search started from comes back with its messages drawn where it was read, and the composer has the
/// keyboard. Before, its header, tabs and composer came back while the transcript between them stayed blank.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchEscapeTranscriptTests {
    /// Open a conversation, search, open a result (in this conversation or in another one) beside the results, with or
    /// without the In filter's popover open, then press Escape as the keyboard does until search is left (the first
    /// press leaves it, with the popover open or not; a second one goes only to a page still open): the conversation shows
    /// its rows again, drawn, at the place it was read before search, and its composer has the keyboard. A further
    /// Escape in the composer hands the keyboard to the transcript, as the composer's keys always do. The critics' walk
    /// had the popover open: its first Escape left search and the transcript stayed empty. Eight conversations hold
    /// results, more than the five whose typeset text the shared cache keeps: the results page's text pass, which kept each
    /// result in its conversation's bucket, evicted the returning conversation's first screen again and again, so the
    /// transcript never applied its rows (fixed by the page's own bucket in `eb622a8fde`; this keeps it fixed).
    @Test(arguments: [0, 1], [false, true])
    func escapingAfterOpeningAResultShowsTheConversationAgain(resultRoom: Int, popover: Bool) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 8, messages: 40)
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1180, height: 760))
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)
        controller.focus.focus(.mainComposer(room))
        let before = SearchWindowTests.middleRow(of: controller)
        controller.perform(.search)
        SearchWindowTests.type("message 20", into: controller.searchField)
        controller.searchField.driver.confirm()
        let search = try #require(controller.search)
        let target = try EventId("$m\(resultRoom)-20:fabric.test")
        await open.scene.settle { search.page.cards.contains { $0.result.record.event == target } }
        #expect(
            search.page.cards.contains { $0.result.record.event == target },
            "\(search.page.cards.map(\.result.record.event.rawValue)) for \(search.page.model.text.text), state \(search.page.model.state)")
        if popover {
            let chip = try #require(search.page.chips.first { $0.role == .in })
            search.page.openFacet(.conversations, under: chip)
        }
        search.page.choose(target)
        await open.scene.settle { open.session.shownRoom == open.rooms[resultRoom] && !controller.timeline.displayed.isEmpty }
        #expect(
            !controller.timeline.displayed.isEmpty,
            "shown \(String(describing: open.session.shownRoom)), transcript of \(String(describing: controller.timeline.model?.room)) with \(controller.timeline.displayed.count) rows, cover \(controller.paneCurtainShows), pane hidden \(controller.pane.view.isHidden)")
        let popoverShown = search.page.popover != nil

        // Act
        Self.pressEscape(in: window)
        await open.scene.settle { search.page.popover == nil || !search.isOpen }
        let firstEscapeLeft = !search.isOpen
        if search.isOpen {
            Self.pressEscape(in: window)
        }
        await open.scene.settle { !search.isOpen && open.session.shownRoom == room && !controller.timeline.displayed.isEmpty }
        let shown = Self.drawing(of: controller)
        let after = SearchWindowTests.middleRow(of: controller)
        let composer = controller.pane.composer?.textView
        let focused = window.firstResponder
        await open.close()

        // Assert
        #expect(popoverShown == popover)
        #expect(!search.isOpen)
        #expect(shown.visible && shown.drawnRows > 0 && shown.rowsWithoutText == 0, "\(shown)")
        #expect(after == before, "read at \(String(describing: after)), before search \(String(describing: before))")
        #expect(composer != nil && focused === composer, "keyboard in \(String(describing: focused)), first Escape left search: \(firstEscapeLeft)")
    }

    /// One press of Escape, delivered to `window` as the keyboard delivers it.
    static func pressEscape(in window: NSWindow) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
            else {
                continue
            }
            window.sendEvent(event)
        }
    }

    /// How the transcript is drawn now: whether its view and every view above it show, and how many rows on screen
    /// have a row view, and how many of those lack their text.
    struct Drawing: CustomStringConvertible {
        /// Whether the transcript's scroll view and its ancestors are shown, with a size, inside the window.
        let visible: Bool
        /// The rows on screen with a row view.
        let drawnRows: Int
        /// Those whose message text is missing.
        let rowsWithoutText: Int
        /// The views above the scroll view that hide it, if any.
        let hiddenBy: [String]

        /// The facts in one line.
        var description: String {
            "visible \(visible), drawn rows \(drawnRows), rows without text \(rowsWithoutText), hidden by \(hiddenBy)"
        }
    }

    /// The transcript's drawing state in `controller`'s window.
    static func drawing(of controller: MainWindowController) -> Drawing {
        let timeline = controller.timeline
        var hiddenBy: [String] = []
        let table = timeline.table
        if table.isHiddenOrHasHiddenAncestor || table.visibleRect.isEmpty {
            hiddenBy.append("table hidden \(table.isHiddenOrHasHiddenAncestor) visible \(table.visibleRect)")
        }
        if let scroll = table.enclosingScrollView, let window = controller.window, let content = window.contentView {
            let middle = scroll.convert(CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: nil)
            let hit = content.hitTest(content.convert(middle, from: nil))
            if let hit, hit !== scroll, !hit.isDescendant(of: scroll) {
                hiddenBy.append("covered at the middle by \(type(of: hit)) \(hit.frame)")
            }
        }
        var withoutText = 0
        var drawn = 0
        let clip = timeline.table.enclosingScrollView?.contentView.documentVisibleRect ?? .zero
        let range = timeline.table.rows(in: clip)
        for index in range.lowerBound..<range.upperBound {
            guard let row = timeline.table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView else {
                continue
            }
            drawn += 1
            if case .message = timeline.displayed[index].content, row.textView.text == nil {
                withoutText += 1
            }
        }
        return Drawing(visible: hiddenBy.isEmpty && clip.height > 0, drawnRows: drawn, rowsWithoutText: withoutText, hiddenBy: hiddenBy)
    }

    /// The rows on screen with a row view.
    static func drawnRows(in controller: MainWindowController) -> Int {
        drawing(of: controller).drawnRows
    }
}
