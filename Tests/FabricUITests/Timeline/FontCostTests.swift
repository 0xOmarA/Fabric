import AppKit
import FabricTestScratchTesting
import FabricTextLayout
import Testing

@testable import FabricUI

/// What fonts a scrolling transcript costs (`FontTable`): every font a frame asks for was made before, once in the
/// process, so a frame makes none and finds none by name. Before the table, every view made its fonts by name on each
/// request, and the main thread of a test process was seen inside font creation for four minutes (2026-11-13).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FontCostTests {
    /// A 200-message transcript, laid out and drawn once, scrolls 3 pt a frame for 40 frames, each frame laid out and
    /// drawn: the frames ask for fonts, and make none.
    @Test func aScrollingTranscriptMakesNoFontAfterItsFirstFrame() async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: .leftToRight, messages: 200, threadOn: 196)
        let view = scene.window.timeline.view
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)

        // Act
        var frames: [FontTableCounts] = []
        for _ in 0..<40 {
            let before = Typeface.fontCounts
            scene.scroll(by: 3)
            view.cacheDisplay(in: view.bounds, to: bitmap)
            frames.append(Typeface.fontCounts.since(before))
        }
        await scene.close()

        // Assert
        #expect(frames.reduce(0) { $0 + $1.requests } > 0, "the frames asked for no font, so this test sees nothing")
        #expect(frames.allSatisfy { $0.creations == 0 }, "fonts made per frame: \(frames.map(\.creations))")
        #expect(frames.allSatisfy { $0.creationsByName == 0 }, "fonts found by name per frame: \(frames.map(\.creationsByName))")
    }
}
