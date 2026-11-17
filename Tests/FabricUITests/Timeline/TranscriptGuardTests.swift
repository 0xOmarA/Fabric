import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
import FabricUI
import Foundation
import Testing

/// The transcript's guards (owner's reports 2026-11-16): the list held when it swaps between two sets of rows on its own,
/// rows with a repeated identity left out, the table saying when row views keep leaving their rows with no update, a
/// row whose text measurement the cache let go measured again rather than taken as no text, and the cache keeping the
/// shown width's heights when a room's entries reach their limit.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TranscriptGuardTests {
    /// Three rows sets, by identity.
    static let a = [TimelineRowID.readMarker, .item(.event(try! EventId("$a")))]
    static let b = [TimelineRowID.readMarker, .item(.event(try! EventId("$b")))]
    static let c = [TimelineRowID.readMarker, .item(.event(try! EventId("$c")))]

    /// A, B, A, B, A with nothing arriving: the third swap holds the list, once; the person's action lets it go.
    @Test func thirdSwapWithNothingArrivingHoldsTheList() {
        // Arrange
        var alarm = ListLoopAlarm()

        // Act
        let holds = [Self.a, Self.b, Self.a, Self.b, Self.a, Self.b].map { alarm.applied(rows: $0, arrived: false) }
        let heldThen = alarm.held
        alarm.personActed()

        // Assert
        #expect(holds == [false, false, false, false, true, false])
        #expect(heldThen)
        #expect(!alarm.held)
    }

    /// Something arriving between the swaps, a third set of rows, or the same set shown again holds nothing.
    @Test func arrivalsNewRowsOrTheSameRowsHoldNothing() {
        // Arrange
        var arriving = ListLoopAlarm()
        var changing = ListLoopAlarm()
        var steady = ListLoopAlarm()

        // Act
        for (index, rows) in [Self.a, Self.b, Self.a, Self.b, Self.a, Self.b].enumerated() {
            _ = arriving.applied(rows: rows, arrived: index == 3)
        }
        for rows in [Self.a, Self.b, Self.c, Self.a, Self.b, Self.c] {
            _ = changing.applied(rows: rows, arrived: false)
        }
        for _ in 0..<8 {
            _ = steady.applied(rows: Self.a, arrived: false)
        }

        // Assert
        #expect(!arriving.held)
        #expect(!changing.held)
        #expect(!steady.held)
    }

    /// A row whose identity an earlier row has is left out, the first of each kept in order.
    @Test func repeatedRowIdentitiesKeepTheFirst() throws {
        // Arrange
        let marker = TimelineItem(id: .readMarker, content: .readMarker)
        let message = TimelineItem(id: .item(.event(try EventId("$x"))), content: .readMarker)
        let rows = [marker, message, message, marker]

        // Act
        let unique = UniqueRows.firstOfEach(rows)

        // Assert
        #expect(unique.rows.map(\.id) == [marker.id, message.id])
        #expect(unique.dropped == 2)
    }

    /// A table whose row views are moved off their rows on pass after pass with no update says so once; one moved off
    /// right before an update ends is put back without a word.
    @Test func rowViewsLeavingTheirRowsWithNoUpdateAreReported() {
        // Arrange
        let quiet = RestlessTable()
        let restless = RestlessTable()

        // Act
        for _ in 0..<(TimelineTableView.restlessPassesBeforeAlarm + 1) {
            quiet.displaceFirstRow()
            quiet.table.beginUpdates()
            quiet.table.endUpdates()
            restless.displaceFirstRow()
            restless.table.needsLayout = true
            restless.window.layoutIfNeeded()
        }

        // Assert
        #expect(!quiet.table.rowViewsKeepLeaving)
        #expect(quiet.table.rowViewsPutBack == TimelineTableView.restlessPassesBeforeAlarm + 1)
        #expect(restless.table.rowViewsKeepLeaving)
        #expect(restless.table.rowViews(offTheirRows: ()) == 0)
    }

    /// The text measurements of the rows shown are let go (a room's cache starts afresh): a row's height is measured
    /// again, the same as the table holds, not the height of a row with no text.
    @Test func rowWhoseMeasurementWasLetGoIsMeasuredAgain() async throws {
        // Arrange
        let room = try RoomId("!guard:example.org")
        let store = try await ListsStore.make()
        try await store.join(room, name: "Guard", members: [ListsStore.alice])
        try await store.sync([ListsMessage("$long", in: room, body: TranscriptRowPlacementTests.long + " " + TranscriptRowPlacementTests.long)])
        let window = TimelineWindow(store: store)
        let model = await window.show(room)
        let timeline = window.timeline
        let index = try #require(timeline.displayed.firstIndex { $0.id == .item(.event(try EventId("$long"))) })
        let item = timeline.displayed[index]
        let width = try #require(timeline.layoutWidth)
        let row = try #require(window.textLayout.textRow(for: item, width: width))
        let measured = try #require(window.heights.measurement(for: row.key, in: model.key))
        for filler in 0..<HeightCache.entriesPerRoom {
            let key = LayoutKey(item: .event(try EventId("$filler\(filler)")), revision: row.key.revision, width: row.key.width, style: row.key.style, details: row.key.details)
            window.heights.store(measured, for: key, in: model.key)
        }
        let letGo = window.heights.measurement(for: row.key, in: model.key) == nil

        // Act
        let height = timeline.height(of: item, width: width, key: model.key)
        let held = timeline.table.rect(ofRow: index).height
        window.close()
        await store.release()

        // Assert
        #expect(letGo, "the cache let the shown row's measurement go")
        #expect(height == held)
    }

    /// A room at its entry limit lets go of its measurements at another width before those at the width being stored,
    /// and starts afresh only when that width's fill it.
    @Test func cacheAtItsLimitKeepsTheWidthBeingStored() async throws {
        // Arrange
        let room = try RoomId("!cache:example.org")
        let store = try await ListsStore.make()
        try await store.join(room, name: "Cache", members: [ListsStore.alice])
        try await store.sync([ListsMessage("$one", in: room, body: "one message")])
        let window = TimelineWindow(store: store)
        let model = await window.show(room)
        let item = try #require(window.timeline.displayed.first { $0.id == .item(.event(try EventId("$one"))) })
        let width = try #require(window.timeline.layoutWidth)
        let row = try #require(window.textLayout.textRow(for: item, width: width))
        let measurement = try #require(window.heights.measurement(for: row.key, in: model.key))
        window.close()
        await store.release()
        let cache = HeightCache()
        let old = try LayoutWidth(points: 400)
        let key = { (index: Int, width: LayoutWidth) in
            LayoutKey(item: .event(try EventId("$k\(index)")), revision: row.key.revision, width: width, style: row.key.style, details: row.key.details)
        }
        for index in 0..<600 {
            cache.store(measurement, for: try key(index, old), in: model.key)
        }
        for index in 0..<400 {
            cache.store(measurement, for: try key(index, row.key.width), in: model.key)
        }

        // Act
        cache.store(measurement, for: try key(999, row.key.width), in: model.key)
        let keptShown = try (0..<400).allSatisfy { cache.measurement(for: try key($0, row.key.width), in: model.key) != nil }
        let keptOld = try (0..<600).contains { cache.measurement(for: try key($0, old), in: model.key) != nil }
        let entries = cache.entryCount

        // Assert
        #expect(keptShown)
        #expect(!keptOld)
        #expect(entries == 401)
    }
}

/// A bare timeline table of ten rows in a window, whose first row view a test moves off its row.
@MainActor
final class RestlessTable: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    /// The window.
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 600), styleMask: [.titled], backing: .buffered, defer: true)
    /// The table.
    let table = TimelineTableView()

    /// A table of ten 40 pt rows, laid out.
    override init() {
        super.init()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 600))
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table
        window.contentView = scroll
        table.reloadData()
        window.layoutIfNeeded()
    }

    /// Ten rows.
    func numberOfRows(in tableView: NSTableView) -> Int { 10 }

    /// Each 40 pt.
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { 40 }

    /// A plain row view.
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { NSTableRowView() }

    /// No cell.
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? { nil }

    /// Moves the first row view 7 pt down, as AppKit's misplacement does.
    func displaceFirstRow() {
        guard let first = (0..<table.numberOfRows).first, let view = table.rowView(atRow: first, makeIfNecessary: true) else {
            return
        }
        view.frame = table.rect(ofRow: first).offsetBy(dx: 0, dy: 7)
    }
}

extension TimelineTableView {
    /// The loaded row views not on their row.
    func rowViews(offTheirRows: Void) -> Int {
        var count = 0
        enumerateAvailableRowViews { view, row in
            if view.frame != rect(ofRow: row) {
                count += 1
            }
        }
        return count
    }
}
