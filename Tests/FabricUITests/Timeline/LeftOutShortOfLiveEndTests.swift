import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// A window short of the live end names no left-out event (`TimelineOutput.newestLeftOutEvent`, DESIGN 3.8.8.7): what
/// it leaves out after its last row is not the conversation's end, so a read there reads nothing past the last shown
/// row; the receipt gate reads the field only at the live end too (`LeftOutReadTests`).
@MainActor
@Suite(.scratchDirectory)
struct LeftOutShortOfLiveEndTests {
    /// 1,000 hidden joins between 60 older and 40 newer messages, a cap of 400: Show Older Messages once moves the window
    /// into the joins, every one of its rows left out and none of them the conversation's end, and the window names no
    /// left-out event; at the newest messages, where nothing follows the last row, it names none either.
    @Test func aWindowShortOfTheLiveEndNamesNoLeftOutEvent() async throws {
        // Arrange
        let store = try await FoldedNewestStretchTests.store(messages: 60, joins: 1_000, after: 40)
        let window = TimelineWindow(store: store)
        let model = window.model(of: FoldedNewestStretchTests.room, visibility: .joinsAndLeavesOff, storedRowCap: 400)
        window.timeline.show(model, history: window.pagination)
        var problems = await WindowEdgeRowTests.readUpToTheOlderRow(window, model)
        let atNewest = Self.leftOut(of: model)

        // Act
        try WindowEdgeRowTests.press(.older, in: window)
        problems += await window.settle(model).problems
        let rows = window.timeline.displayed.map(\.id)
        let reachesLiveEnd = model.reachesLiveEnd
        let inTheJoins = Self.leftOut(of: model)
        window.close()
        await store.release()

        // Assert
        #expect(problems.isEmpty, "\(problems)")
        #expect(rows == [.windowEdge(.older), .windowEdge(.newer)])
        #expect(!reachesLiveEnd)
        #expect(inTheJoins == .some(nil))
        #expect(atNewest == .some(nil))
    }

    /// The left-out event the model's loaded window names; nil while nothing is loaded.
    static func leftOut(of model: TimelineModel) -> EventId?? {
        switch model.content {
        case .loaded(let loaded), .failedKeeping(let loaded, _): loaded.output.newestLeftOutEvent
        case .loading, .failed: nil
        }
    }
}
