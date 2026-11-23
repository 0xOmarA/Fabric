import AppKit
import FabricCore
import FabricStrings
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// Expanding the end of a conversation keeps the first visible part of the message in place.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MessageBodyExpansionTests {
    /// A 70-line final message takes a short row until Show More opens it with its first lines in view, never jumping
    /// to its last line (a conversation shorter than the window is bottom-aligned, so the top may rise to the list's top).
    @Test func expandingTheLastMessageDoesNotJumpToItsLastLine() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!long-message:example.org")
        try await store.join(room, name: "Long messages", members: [ListsStore.alice, ListsStore.bob])
        let lines = (1...70).map { "Line \($0) of the note" }.joined(separator: "\\n")
        try await store.sync([ListsMessage(
            "$long", in: room, from: ListsStore.bob, type: "m.room.message", content: #"{"msgtype":"m.text","body":"\#(lines)"}"#,
            at: 1_700_000_000_000)])
        let window = TimelineWindow(store: store)
        let host = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 720, height: 500), styleMask: [.titled], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        let timeline = window.timeline
        host.contentViewController = timeline
        let model = window.model(of: room)
        timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        let index = timeline.displayed.count - 1
        let row = try #require(timeline.table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView)
        row.layoutSubtreeIfNeeded()
        let button = try #require(row.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == L10n.searchPageShowMore() })
        let frame = timeline.table.rect(ofRow: index)
        let offset = frame.minY - timeline.scrollView.contentView.bounds.minY

        // Act
        button.performClick(nil)
        timeline.view.layoutSubtreeIfNeeded()
        let expanded = timeline.table.rect(ofRow: index)
        let expandedOffset = expanded.minY - timeline.scrollView.contentView.bounds.minY
        let visibleHeight = timeline.scrollView.contentView.bounds.height
        host.close()

        // Assert
        #expect(frame.height < 300)
        #expect(expanded.height > 1_500)
        #expect(expandedOffset >= 0 && expandedOffset <= offset && expandedOffset < visibleHeight - 44, "row top \(offset) -> \(expandedOffset), row \(frame) -> \(expanded)")
        #expect(button.isHidden)
    }
}
