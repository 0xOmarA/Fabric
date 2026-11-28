import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A location shared with its accuracy, in the smallest window, light and dark (C-219: no scene showed a narrow
/// location card with accuracy): Chloé's "Studio, third floor" within 35 m at the live end of Design Review.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct NarrowLocationRenders {
    /// Mistake: the card or its place's name missing in the narrow window.
    @Test func aNarrowLocationCardShowsItsPlace() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "location-narrow")

        // Act
        let run = try await DesignScene.run(seeding: [.designReview(.relations)]) { scene, corpus in
            let room = try #require(corpus.manifest.rooms[.designReview])
            let shared = try await corpus.peerSends(
                ["msgtype": "m.location", "body": "Studio, third floor", "geo_uri": "geo:59.3293,18.0686;u=35"],
                type: "m.room.message", from: .chloe, in: room)
            await scene.show(room, at: .liveEnd, in: corpus.session)
            let window = try #require(scene.composition.window)
            try await scene.settle("the shared location in the transcript") {
                TimelineItem.contains(row: .item(.event(shared)), in: window.timeline.displayed)
            }
            var outputs: [RenderOutput] = []
            var lines: [[String]] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s8", state: "location-narrow", appearance: appearance, size: .small)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                lines.append(RenderedTranscript.rowLines(in: try #require(scene.window)))
            }
            return (outputs, lines)
        }

        // Assert
        let (outputs, lines) = run.value
        #expect(outputs.count == RenderSet.a.appearances.count)
        #expect(lines.allSatisfy { $0.contains { $0.contains("Studio, third floor") } }, "\(lines.first ?? [])")
    }
}
