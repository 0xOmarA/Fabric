import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
import Testing

@testable import FabricUI

/// A message is never folded where it is read (the owner, 2026-11-24, DECISIONS "Folding"): the transcript measures and
/// scrolls by the whole message, however long.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LongMessageShowsWholeTests {
    /// The account's own 300-line message ends the conversation: its row is as tall as all its text in the first settled
    /// frame, offers no "Show More", and the list stands at its end with the message's last line in view above the bottom.
    @Test func aThreeHundredLineOwnMessageEndsTheListWhole() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!long-message:example.org")
        try await store.join(room, name: "Long messages", members: [ListsStore.alice, ListsStore.bob])
        let lines = (1...300).map { "Line \($0) of the note" }.joined(separator: "\\n")
        try await store.sync([
            ListsMessage("$before", in: room, from: ListsStore.bob, type: "m.room.message", content: #"{"msgtype":"m.text","body":"before"}"#, at: 1_700_000_000_000),
            ListsMessage("$long", in: room, from: ListsStore.me, type: "m.room.message", content: #"{"msgtype":"m.text","body":"\#(lines)"}"#, at: 1_700_000_100_000),
        ])
        let window = TimelineWindow(store: store)
        let host = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        let timeline = window.timeline
        host.contentViewController = timeline

        // Act
        let model = window.model(of: room)
        timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        timeline.view.layoutSubtreeIfNeeded()
        let index = timeline.displayed.count - 1
        let row = try #require(timeline.table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView)
        row.layoutSubtreeIfNeeded()
        let text = try #require(row.textView.text)
        let frame = timeline.table.rect(ofRow: index)
        let visible = timeline.scrollView.contentView.documentVisibleRect
        let rowsHeight = timeline.table.rowsHeight
        let showMore = row.subviews.contains { !$0.isHidden && $0.accessibilityLabel() == L10n.searchPageShowMore() }
        host.close()

        // Assert
        #expect(timeline.displayed.last?.id == .item(.event(try EventId("$long"))))
        #expect(text.lines.count >= 300)
        #expect(frame.height >= CGFloat(text.size.height), "row \(frame.height), text \(text.size.height)")
        #expect(row.textView.frame.height >= CGFloat(text.size.height))
        #expect(!showMore)
        #expect(visible.maxY >= rowsHeight - 1, "the list shows down to \(visible.maxY) of \(rowsHeight)")
        #expect(frame.maxY <= visible.maxY + 0.5, "the message ends at \(frame.maxY), the view at \(visible.maxY)")
    }
}
