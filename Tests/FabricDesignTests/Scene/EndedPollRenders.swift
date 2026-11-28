import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Row 5's ended poll as the transcript draws it, light and dark (A50: no render showed an ended poll's result rows or
/// its winner mark): Bob's "Ship the sidebar this week?" after Bob ended it, its answers with their counts and the top
/// answer marked.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EndedPollRenders {
    /// Mistake: the ended poll left off screen, or drawn without its question.
    @Test func anEndedPollRendersItsResults() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "ended-poll")

        // Act
        let run = try await DesignScene.run(seeding: [.row(.polls)]) { scene, corpus in
            let room = try #require(corpus.manifest.rooms[.designReview])
            let ended = try corpus.event("poll-ended")
            await scene.show(room, at: .around(ended), in: corpus.session)
            var outputs: [RenderOutput] = []
            var lines: [[String]] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s8", state: "poll-ended", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                lines.append(RenderedTranscript.rowLines(in: try #require(scene.window)))
            }
            return (outputs, lines)
        }

        // Assert
        let (outputs, lines) = run.value
        #expect(outputs.count == RenderSet.a.appearances.count)
        #expect(lines.allSatisfy { $0.contains { $0.contains("Ship the sidebar this week?") } }, "\(lines.first ?? [])")
    }
}
