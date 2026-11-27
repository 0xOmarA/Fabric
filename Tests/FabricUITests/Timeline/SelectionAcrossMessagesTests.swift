import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// A drag selection goes on through the messages it reaches, as a transcript in a browser selects (B-130: a drag from
/// one message to another two rows down selected four letters of the first and nothing more).
@MainActor
@Suite(.scratchDirectory)
struct SelectionAcrossMessagesTests {
    /// The room.
    static let room = try! RoomId("!select:example.org")

    /// Three messages from Alice: a drag from the second word of the first to the middle of the third selects the first
    /// from that word to its end, the second whole and the third up to the pointer; the hover strip stays away while the
    /// drag runs; Copy writes the passage, each part under Alice's name, the parts a blank line apart.
    @Test func aDragSelectsThroughTheMessagesItReaches() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Select", members: [ListsStore.alice])
        try await store.sync([
            ListsMessage("$s1", in: Self.room, from: ListsStore.alice, body: "First message words", at: 1_756_000_000_000),
            ListsMessage("$s2", in: Self.room, from: ListsStore.alice, body: "Second message", at: 1_756_000_001_000),
            ListsMessage("$s3", in: Self.room, from: ListsStore.alice, body: "Third message ends here", at: 1_756_000_002_000),
        ])
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        await window.run { model.backward == .idle && window.scheduler.state == .paused }
        window.layout()
        let timeline = window.timeline
        let rows = try ["$s1", "$s2", "$s3"].map { id in
            let index = try #require(timeline.displayed.firstIndex { $0.id == .item(.event(try EventId(id))) })
            return try #require(timeline.table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView)
        }
        let first = try checked(0, of: rows, "the three messages' rows").textView
        let third = try checked(2, of: rows, "the three messages' rows").textView
        let press = first.convert(NSPoint(x: first.bounds.minX + 50, y: first.bounds.midY), to: nil)
        let release = third.convert(NSPoint(x: third.bounds.minX + 60, y: third.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        }
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("select-across-\(UUID().uuidString)"))
        rows.forEach { $0.textView.copyPasteboard = pasteboard }

        // Act
        first.mouseDown(with: try event(.leftMouseDown, at: press))
        first.mouseDragged(with: try event(.leftMouseDragged, at: release))
        let stripDuringDrag = timeline.hoverBar.isHidden
        first.mouseUp(with: try event(.leftMouseUp, at: release))
        let selected = rows.map { $0.textView.selectedText ?? "" }
        first.copy(nil)
        let copied = pasteboard.string(forType: .string) ?? ""
        window.close()
        await store.release()

        // Assert
        #expect(selected[0].hasSuffix("words") && selected[0].count < "First message words".count, "\(selected)")
        #expect(selected[1] == "Second message", "\(selected)")
        #expect(selected[2].hasPrefix("Third") && selected[2].count < "Third message ends here".count, "\(selected)")
        #expect(stripDuringDrag)
        let firstItem = try #require(try checked(0, of: rows, "the three messages' rows").item)
        let name = TimelineText.senderName(try #require(TimelineRowHeader.header(of: firstItem.content)).senderLabel)
        #expect(copied == "\(name)\n\(selected[0])\n\n\(name)\n\(selected[1])\n\n\(name)\n\(selected[2])", "\(copied)")
    }
}
