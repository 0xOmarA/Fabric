import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Every row of the transcript is drawn where the table holds it (owner's report 2026-11-16, "I keep trying to scroll
/// down and I can't"): one update that changes a row's kind and height (a message the person deletes becomes its
/// removal line) and takes away the New line below it left every row view under the changed row at its old place. The
/// newest message was then drawn below the end of the transcript, cut off where no scroll reaches, with a blank band
/// where the shift began, until the conversation was opened again.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TranscriptRowPlacementTests {
    /// The conversation.
    static let room = try! RoomId("!placement:example.org")
    /// A message long enough to wrap onto two lines in the window, so its removal line is shorter than it.
    static let long =
        "Sharing a few field notes from our launch research before the review, the strongest signal is keeping the first week simple and visible for everyone."

    /// The conversation's messages: forty from Alice and Bob in turn, long and short, a minute apart, about three
    /// screens of rows.
    static func messages() -> [ListsMessage] {
        (0..<40).map { index in
            ListsMessage(
                "$m\(index)", in: room, from: index.isMultiple(of: 2) ? ListsStore.alice : ListsStore.bob,
                body: index.isMultiple(of: 3) ? long : "message \(index)", at: 1_700_000_000_000 + Int64(index) * 60_000)
        }
    }

    /// The loaded row views that are not on their row, as "row: view's frame, row's rectangle".
    static func misplaced(in timeline: TimelineViewController) -> [String] {
        let table = timeline.table
        var found: [String] = []
        table.enumerateAvailableRowViews { view, row in
            let rect = table.rect(ofRow: row)
            if abs(view.frame.minY - rect.minY) > 0.5 || abs(view.frame.height - rect.height) > 0.5 {
                found.append("\(row): \(view.frame) on \(rect)")
            }
        }
        return found
    }

    /// Whether `item` is the New line.
    static func isNewLine(_ item: TimelineItem) -> Bool {
        if case .readMarker = item.content { true } else { false }
    }

    /// The person reads the conversation at its end with the New line after the 36th message, and deletes the tenth,
    /// a screen and more above what shows: in one update its row becomes the shorter removal line and the New line goes
    /// (the person's own latest event follows it). Every row view on screen stays on its row, and the newest message's
    /// view ends where the transcript ends. The test runs frames only, with no layout pass of its own, so the rows are
    /// read as the update left them.
    @Test func deletingAMessageAboveTheNewLineKeepsEveryRowInPlace() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Placement", members: [ListsStore.alice, ListsStore.bob])
        try await store.sync(Self.messages())
        try await store.receipt(Self.room, from: ListsStore.me, at: "$m35")
        let window = TimelineWindow(store: store)
        _ = await window.show(Self.room)
        let timeline = window.timeline
        await window.run { timeline.displayed.contains(where: Self.isNewLine) }
        let deleted = TimelineRowID.item(.event(try EventId("$m9")))
        let deletedBefore = try #require(timeline.displayed.firstIndex { $0.id == deleted })
        let newLineBefore = try #require(timeline.displayed.firstIndex(where: Self.isNewLine))
        let heightBefore = timeline.table.rect(ofRow: deletedBefore).height
        let offScreen = timeline.table.rect(ofRow: deletedBefore).maxY < timeline.scrollView.contentView.bounds.minY - timeline.scrollView.contentView.bounds.height

        // Act
        try await store.sync([ListsMessage("$delete", in: Self.room, from: ListsStore.me, type: "m.room.redaction", content: #"{"redacts":"$m9"}"#, at: 1_700_001_000_000)])
        await window.frames.run {
            guard let row = timeline.displayed.first(where: { $0.id == deleted }), case .redacted = row.content else {
                return false
            }
            return !timeline.displayed.contains(where: Self.isNewLine)
        }
        let deletedAfter = try #require(timeline.displayed.firstIndex { $0.id == deleted })
        let heightAfter = timeline.table.rect(ofRow: deletedAfter).height
        let misplaced = Self.misplaced(in: timeline)
        let last = timeline.table.numberOfRows - 1
        let newest = timeline.table.rowView(atRow: last, makeIfNecessary: false)?.frame
        let tableEnd = timeline.table.bounds.height
        let putBack = timeline.table.rowViewsPutBack
        window.close()
        await store.release()

        // Assert
        #expect(deletedBefore < newLineBefore, "the deleted message lies above the New line")
        #expect(offScreen, "the deleted message lies more than a screen above the viewport")
        #expect(heightAfter != heightBefore, "the deleted message's row changed height: \(heightBefore) to \(heightAfter)")
        #expect(misplaced.isEmpty, "row views off their rows: \(misplaced)")
        #expect(newest?.maxY == tableEnd)
        #expect(putBack > 0, "the update left row views off their rows, which the table put back")
    }
}

