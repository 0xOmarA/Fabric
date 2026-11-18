import AppKit
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

@testable import FabricUI

/// A row an assistive client reaches while it is not loaded answers its own words (row K6). AppKit asks the table's
/// delegate for a cell of every row it walks, loaded or not, and was handed the same reused cell each time, which
/// answered from the row view it had last served: from outside, every row not loaded read row 18's words and parts. Here
/// the delegate is asked as AppKit asks, for two rows with no row view, and each cell is read at once, as AppKit reads it.
/// The words of a loaded row's own cell stay its own throughout.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct OffscreenRowWordsTests {
    /// The room.
    static let room = try! RoomId("!offscreen:example.org")

    /// Sixty messages with words of their own, shown at the newest: two of the oldest rows, which have no row view, each
    /// answer their own message's words and list no parts, and the newest row's cell still answers its own.
    @Test func twoRowsThatAreNotLoadedEachAnswerTheirOwnWords() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Offscreen", members: [ListsStore.alice])
        _ = try await store.sync((0..<60).map { index in
            ListsMessage("$o\(index)", in: Self.room, from: ListsStore.alice, body: "message number \(index) only", at: 1_700_000_100_000 + Int64(index) * 1_000)
        })
        let window = TimelineWindow(store: store)
        _ = await window.show(Self.room)
        let table = window.timeline.table
        let column = table.tableColumns.first
        let unloaded = window.timeline.displayed.indices.filter { table.rowView(atRow: $0, makeIfNecessary: false) == nil }
        let first = try #require(unloaded.first { Self.number(of: window.timeline.displayed[$0]) != nil })
        let second = try #require(unloaded.last { $0 != first && Self.number(of: window.timeline.displayed[$0]) != nil })
        let newest = try #require(window.timeline.displayed.indices.last { table.rowView(atRow: $0, makeIfNecessary: false) != nil })
        let newestCell = try #require(table.view(atColumn: 0, row: newest, makeIfNecessary: false) as? TimelineRowCell)
        let newestWords = newestCell.element.accessibilityLabel() ?? ""

        // Act
        let firstCell = window.timeline.tableView(table, viewFor: column, row: first) as? TimelineRowCell
        let firstWords = firstCell?.element.accessibilityLabel() ?? ""
        let firstParts = firstCell?.element.accessibilityChildren() ?? []
        let secondCell = window.timeline.tableView(table, viewFor: column, row: second) as? TimelineRowCell
        let secondWords = secondCell?.element.accessibilityLabel() ?? ""
        let newestAfter = newestCell.element.accessibilityLabel() ?? ""
        let firstNumber = Self.number(of: window.timeline.displayed[first])
        let secondNumber = Self.number(of: window.timeline.displayed[second])
        await store.release()

        // Assert
        #expect(firstWords.contains("message number \(firstNumber ?? -1) only"), "row \(first) answers “\(firstWords)”")
        #expect(secondWords.contains("message number \(secondNumber ?? -1) only"), "row \(second) answers “\(secondWords)”")
        #expect(firstParts.isEmpty, "a row that is not loaded lists parts: \(firstParts)")
        #expect(!newestWords.isEmpty && newestAfter == newestWords, "the newest row's own cell answered “\(newestWords)”, then “\(newestAfter)”")
    }

    /// The number of a message row's event (`$o12` is 12); nil for any other row (a day line).
    static func number(of item: TimelineItem) -> Int? {
        guard let event = item.shownEvent, event.rawValue.hasPrefix("$o") else {
            return nil
        }
        return Int(event.rawValue.dropFirst(2))
    }
}
