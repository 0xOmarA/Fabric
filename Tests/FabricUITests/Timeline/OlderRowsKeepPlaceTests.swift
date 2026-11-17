import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// Older messages arriving above the person who reads at the top of the list leave every row on screen where it was
/// (ES 1.8.5, C93). Found 2026-11-17: each time the window grew while the list sat at its top, every row on screen moved
/// up by a day line's height, because the day line above the first message takes a new identity as older messages of its
/// day arrive.
@MainActor
@Suite(.scratchDirectory)
struct OlderRowsKeepPlaceTests {
    /// The room.
    static let room = try! RoomId("!older:example.org")

    /// 1,200 messages of one day, opened at the newest and scrolled to the top four times: each time the window grows by a
    /// page above, no row on screen moves, and the list never shows a set of rows twice.
    @Test func olderMessagesLoadingAboveMoveNoRowOnScreen() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Older", members: [ListsStore.alice])
        let messages = (0..<1_200).map {
            ListsMessage("$m\($0)", in: Self.room, from: ListsStore.alice, body: "message \($0)", at: 1_756_000_000_000 + Int64($0) * 1_000)
        }
        for first in stride(from: 0, to: messages.count, by: 500) {
            try await store.sync(Array(messages[first..<min(first + 500, messages.count)]))
        }
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room)
        window.timeline.show(model, history: window.pagination)
        var problems = await window.settle(model).problems
        var grown = 0

        // Act
        for _ in 0..<4 {
            let rows = window.timeline.displayed.count
            let clip = window.timeline.scrollView.contentView
            clip.scroll(to: .zero)
            window.timeline.scrollView.reflectScrolledClipView(clip)
            window.layout()
            problems += await window.settle(model).problems
            grown += window.timeline.displayed.count > rows ? 1 : 0
        }

        // Assert
        #expect(problems.isEmpty, "\(problems)")
        #expect(grown == 3)
        window.close()
        await store.release()
    }
}
