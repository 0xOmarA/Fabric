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
    /// After paging back past the newer messages, the older window ends amid hidden joins. Those joins never
    /// stand in for the room's live end when deciding which event the reader has reached.
    @Test func aWindowShortOfTheLiveEndNamesNoLeftOutEvent() async throws {
        // Arrange
        let (store, window, model) = try await WindowEdgeRowTests.open()
        var problems = await WindowEdgeRowTests.readUpToTheOlderRow(window, model)
        let atNewest = Self.leftOut(of: model)

        // Act
        try await WindowEdgeRowTests.moveBehindTheCap(window, model)
        problems += await window.settle(model).problems
        let rows = window.timeline.displayed.map(\.id)
        let reachesLiveEnd = model.reachesLiveEnd
        let inTheJoins = Self.leftOut(of: model)
        window.close()
        await store.release()

        // Assert
        #expect(problems.isEmpty, "\(problems)")
        #expect(rows.last == .windowEdge(.newer))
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
