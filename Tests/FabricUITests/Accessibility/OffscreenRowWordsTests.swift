import AppKit
import FabricComponents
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
        _ = try await store.sync(Self.messages)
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

    /// A row AppKit reads while it is not loaded lists none of the parts it draws (its link here), keeps its controls
    /// and answers its own words. To read it, AppKit has a reused row view configured for the row, adds a cell to it and
    /// sets it in the table at the row's place, outside what the table keeps loaded; for a drawn part an assistive
    /// client gets a parent element that is not equal to the element listing it (row K6: 24 pictures). The newest
    /// row's own element still lists its link and is its parent.
    @Test func aRowReadWhileNotLoadedListsNoDrawnParts() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Offscreen", members: [ListsStore.alice])
        _ = try await store.sync(Self.messages)
        let window = TimelineWindow(store: store)
        _ = await window.show(Self.room)
        let table = window.timeline.table
        let column = table.tableColumns.first
        let unloaded = try #require(window.timeline.displayed.indices.first { row in
            table.rowView(atRow: row, makeIfNecessary: false) == nil && Self.number(of: window.timeline.displayed[row]) != nil
        })
        let newest = try #require(window.timeline.displayed.indices.last { table.rowView(atRow: $0, makeIfNecessary: false) != nil })
        let newestCell = try #require(table.view(atColumn: 0, row: newest, makeIfNecessary: false) as? TimelineRowCell)

        let layout = window.timeline.environment.textLayout
        let model = try #require(window.timeline.model)
        let width = try #require(window.timeline.layoutWidth)
        await layout.prepare(layout.unprepared([window.timeline.displayed[unloaded]], in: model.key, width: width), in: model.key)

        // Act
        let read = try #require(window.timeline.tableView(table, rowViewForRow: unloaded) as? TimelineRowView)
        let cell = try #require(window.timeline.tableView(table, viewFor: column, row: unloaded) as? TimelineRowCell)
        read.addSubview(cell)
        read.frame = table.rect(ofRow: unloaded)
        table.addSubview(read)
        let rowParts = read.accessibilityChildren() ?? []
        let listed = cell.element.accessibilityChildren() ?? []
        let words = cell.element.accessibilityLabel() ?? ""
        let outsideLoaded = !read.frame.intersects(table.preparedContentRect)
        read.removeFromSuperview()
        cell.removeFromSuperview()
        let newestLinks = (newestCell.element.accessibilityChildren() ?? []).compactMap { $0 as? TextRegionElement }
        let strays = newestLinks.filter { link in
            let parent: Any? = link.accessibilityParent()
            return (parent as AnyObject?) !== newestCell.element
        }
        let number = Self.number(of: window.timeline.displayed[unloaded])
        await store.release()

        // Assert
        #expect(!rowParts.isEmpty && outsideLoaded, "row \(unloaded) has \(rowParts.count) parts; outside what is loaded: \(outsideLoaded)")
        #expect(rowParts.contains { $0 is TextRegionElement } && !listed.contains { $0 is NSAccessibilityElement }, "the element of a row read while not loaded lists \(listed)")
        #expect(listed.count == rowParts.filter { !($0 is NSAccessibilityElement) }.count, "the row's controls: \(listed.count) listed of \(rowParts.count) parts")
        #expect(words.contains("message number \(number ?? -1) only"), "row \(unloaded) answers “\(words)”")
        #expect(!newestLinks.isEmpty && strays.isEmpty, "the newest row lists \(newestLinks.count) links, \(strays.count) naming another parent")
    }

    /// Sixty messages with words and a link of their own.
    static var messages: [ListsMessage] {
        (0..<60).map { index in
            let content = #"{"msgtype":"m.text","body":"message number \#(index) only https://example.org/\#(index)","format":"org.matrix.custom.html","formatted_body":"message number \#(index) only <a href='https://example.org/\#(index)'>page \#(index)</a>"}"#
            return ListsMessage("$o\(index)", in: room, from: ListsStore.alice, type: "m.room.message", content: content, at: 1_700_000_100_000 + Int64(index) * 1_000)
        }
    }

    /// The number of a message row's event (`$o12` is 12); nil for any other row (a day line).
    static func number(of item: TimelineItem) -> Int? {
        guard let event = item.shownEvent, event.rawValue.hasPrefix("$o") else {
            return nil
        }
        return Int(event.rawValue.dropFirst(2))
    }
}
