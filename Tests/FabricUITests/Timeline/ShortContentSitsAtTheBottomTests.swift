import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// A list whose rows are shorter than its pane sits at the pane's bottom edge, above the message box, as Slack keeps a
/// short conversation (DESIGN 3.8.1, `states/063`): its newest row's bottom is the pane's bottom, and older rows that
/// load above leave every row on screen where it is.
@MainActor
@Suite(.scratchDirectory)
struct ShortContentSitsAtTheBottomTests {
    /// The room.
    static let room = try! RoomId("!short:example.org")

    /// A conversation of three messages: the last one's bottom is the pane's bottom, and the first one starts well
    /// below the pane's top.
    @Test func threeMessagesSitAtTheBottomOfThePane() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Short", members: [ListsStore.alice])
        try await store.sync((0..<3).map { ListsMessage("$s\($0)", in: Self.room, from: ListsStore.alice, body: "short \($0)", at: 1_756_000_000_000 + Int64($0) * 1_000) })
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room)

        // Act
        window.timeline.show(model, history: window.pagination)
        let run = await window.settle(model)
        let pane = window.timeline.scrollView.contentView.bounds.height
        let places = window.visibleOffsets()
        let last = try #require(window.timeline.displayed.last).id
        let first = try #require(window.timeline.displayed.first).id

        // Assert
        #expect(run.problems.isEmpty, "\(run.problems)")
        #expect(abs((places[last].map { $0.offset + $0.height } ?? 0) - pane) < 0.5, "the newest row ends at \(String(describing: places[last])) in a pane \(pane) tall; the rows \(window.timeline.table.rowsHeight) tall, the pane \(window.timeline.scrollView.contentView.bounds), its class \(type(of: window.timeline.scrollView.contentView)), \(window.timeline.table.numberOfRows) rows")
        #expect((places[first]?.offset ?? 0) > pane / 2, "the first row starts at \(String(describing: places[first]))")
        window.close()
        await store.release()
    }

    /// A conversation whose newest stretch folds to one line shows that line alone at first, then the messages before
    /// it as its window grows: the folded line stays at the pane's bottom the whole time, and no row on screen moves.
    @Test func olderRowsLoadingAboveAShortListMoveNoRow() async throws {
        // Arrange
        let store = try await FoldedNewestStretchTests.store(messages: 150, joins: 450)
        let window = TimelineWindow(store: store)
        let model = window.model(of: FoldedNewestStretchTests.room)

        // Act
        window.timeline.show(model, history: window.pagination)
        let run = await window.settle(model)

        // Assert
        #expect(run.updates.count > 1, "the window grew: \(run.updates.count) updates")
        #expect(run.problems.isEmpty, "\(run.problems)")
        window.close()
        await store.release()
    }

    /// A conversation of 8 long messages, taller than the pane, seven of them then deleted at once: each becomes its
    /// one-line removal row, the list becomes shorter than its pane, and its newest row's bottom is the pane's bottom.
    @Test func aDeletionThatMakesTheListShortLeavesItAtTheBottom() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Short", members: [ListsStore.alice])
        let long = String(repeating: "a long message that wraps over several lines of the list ", count: 6)
        try await store.sync((0..<8).map { ListsMessage("$d\($0)", in: Self.room, from: ListsStore.alice, body: "\(long)\($0)", at: 1_756_000_000_000 + Int64($0) * 60_000) })
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room)
        window.timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        let tall = window.timeline.table.rowsHeight

        // Act
        // The live query can receive the deletion before sync returns. Count from before the write.
        let drained = model.statistics.recordsDrained
        try await store.sync((0..<7).map { ListsMessage("$x\($0)", in: Self.room, from: ListsStore.alice, type: "m.room.redaction", content: #"{"redacts":"$d\#($0)"}"#, at: 1_756_100_000_000 + Int64($0)) })
        await window.run { model.statistics.recordsDrained > drained }
        _ = await window.settle(model)
        let pane = window.timeline.scrollView.contentView.bounds.height
        let places = window.visibleOffsets()
        let last = try #require(window.timeline.displayed.last).id

        // Assert
        #expect(tall > pane, "the list was \(tall) tall before the deletion, in a pane \(pane) tall")
        #expect(window.timeline.table.rowsHeight < pane, "the list is \(window.timeline.table.rowsHeight) tall in a pane \(pane) tall")
        #expect(abs((places[last].map { $0.offset + $0.height } ?? 0) - pane) < 0.5, "the newest row ends at \(String(describing: places[last])) in a pane \(pane) tall")
        window.close()
        await store.release()
    }

    /// A thread of three replies shown in the list: its newest reply's bottom is the pane's bottom.
    @Test func aThreadOfThreeRepliesSitsAtTheBottom() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!shortthread:example.org")
        try await ThreadCardWorkTests.seedThread(in: room, replies: 3, store: store)
        let window = TimelineWindow(store: store)
        let model = window.model(of: room, thread: .thread(root: try EventId(ThreadCardWorkTests.root(of: room))))

        // Act
        window.timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        let pane = window.timeline.scrollView.contentView.bounds.height
        let places = window.visibleOffsets()
        let last = try #require(window.timeline.displayed.last).id

        // Assert
        #expect(abs((places[last].map { $0.offset + $0.height } ?? 0) - pane) < 0.5, "the newest reply ends at \(String(describing: places[last])) in a pane \(pane) tall")
        window.close()
        await store.release()
    }

    /// A short conversation with a picture asks for the picture once while it shows: no row leaves what the list counts
    /// as shown and comes back, which would release the picture and ask for it again (a picture that blinks out and
    /// loads again).
    @Test func aShortListsPictureIsAskedForOnce() async throws {
        // Arrange
        let media = TimelineMediaInterestTests.RecordingMedia()
        let interest = TimelineMediaInterest(source: media)
        let store = try await ListsStore.make(named: "shortpicture")
        try await store.join(TimelineMediaInterestTests.room, name: "Media", members: [ListsStore.alice])
        try await store.sync([TimelineMediaInterestTests.photo(0)])
        let window = TimelineWindow(store: store, media: interest)
        let model = window.model(of: TimelineMediaInterestTests.room)

        // Act
        window.timeline.show(model, history: window.pagination)
        let run = await window.settle(model)
        let pane = window.timeline.scrollView.contentView.bounds.height

        // Assert
        #expect(run.problems.isEmpty, "\(run.problems)")
        #expect(window.timeline.table.rowsHeight < pane, "the list is \(window.timeline.table.rowsHeight) tall in a pane \(pane) tall")
        #expect(media.subscribed.count == 1, "asked: \(media.subscribed)")
        #expect(interest.statistics.releases == 0)
        window.close()
        await store.release()
    }
}
