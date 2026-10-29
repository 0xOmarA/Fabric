import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Scrolling a timeline from the live edge to the top of its stored history through the window's pages (ES 1.8.5, DC
/// 7.8), in exact page loads and with the 400-row bound held: the deterministic counterpart of `TimelineBudgetTests`'
/// clause that a scroll of the 400-row window reaches the top through the window's pages (scripts/coverage-suspended.txt).
@MainActor
@Suite(.scratchDirectory)
struct TimelineScrollToTopTests {
    /// The room.
    static let room = try! RoomId("!top:example.org")
    /// Midnight UTC of 15 November 2023, in milliseconds.
    static let dayTwo: Int64 = 1_700_006_400_000

    /// A room of 500 stored messages, a window and a page, scrolled up from the live edge: three page loads grow the
    /// window from 100 rows to 400, a fourth moves it 100 rows older so its first message is the oldest, and a fifth
    /// brings the room's state rows above it into the window, which then starts at the history-visibility boundary,
    /// the top. No application holds more than 400 messages, each shows a contiguous run of them, and a
    /// further scroll at the top asks for no read.
    @Test func scrollFromTheLiveEdgeReachesTheTopInExactPageLoads() async throws {
        // Arrange
        let store = try await PresentationStore.make()
        try await store.join(Self.room, name: "Long", members: [PresentationStore.alice])
        for batch in 0..<5 {
            try await store.sync(
                (0..<100).map { index in
                    let number = batch * 100 + index
                    return TestMessage("$m\(number)", in: Self.room, body: "message \(number)", at: Self.dayTwo + Int64(number))
                })
        }
        let frames = TestFrames()
        let model = TimelineModel(context: store.timelineContext(frames: frames), room: Self.room, thread: .main)
        await frames.run { model.statistics.applications == 1 }
        var windows: [ScrolledWindow] = [ScrolledWindow(messages: Self.messageNumbers(of: model))]

        // Act
        var loads = 0
        while Self.older(of: model) == .stored, loads < 20 {
            loads += 1
            model.loadOlder()
            await frames.run { model.statistics.applications == loads + 1 }
            windows.append(ScrolledWindow(messages: Self.messageNumbers(of: model)))
        }
        let olderAtTheTop = Self.older(of: model)
        let readsAtTheTop = model.statistics.readsStarted
        model.loadOlder()
        let askedAtTheTop = frames.hasRequests

        // Assert
        #expect(loads == 5)
        #expect(windows.map(\.messages.count) == [100, 200, 300, 400, 400, 300])
        #expect(windows.map { $0.messages.first ?? -1 } == [400, 300, 200, 100, 0, 0])
        #expect(windows.allSatisfy { $0.isContiguous })
        #expect(model.windowRows.value == 400)
        #expect(olderAtTheTop == .boundary(.visibilityLimit))
        #expect(!askedAtTheTop)
        #expect(model.statistics.readsStarted == readsAtTheTop)
        await store.release()
    }

    /// What lies before the window's first row, while a window is loaded.
    static func older(of model: TimelineModel) -> OlderHistory? {
        guard case .loaded(let loaded) = model.content else {
            return nil
        }
        return loaded.output.older
    }

    /// The numbers of the messages in the window's rows, oldest first.
    static func messageNumbers(of model: TimelineModel) -> [Int] {
        model.rows.compactMap { row -> Int? in
            guard case .item(.event(let event)) = row.id else {
                return nil
            }
            return Int(event.rawValue.dropFirst(2))
        }
    }
}

/// The messages one application of the window showed.
struct ScrolledWindow: Sendable, Equatable {
    /// Their numbers, oldest first.
    let messages: [Int]

    /// Whether they are a run of consecutive messages, none skipped.
    var isContiguous: Bool {
        zip(messages, messages.dropFirst()).allSatisfy { $1 == $0 + 1 }
    }
}
