import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The harness's self-test renders (DESIGN.md 4.3, W14.17's row): each corpus row the corpus builds, seeded alone in a
/// scene of its own and shown in today's main window, rendered in light and in dark (a case each) into the run folder
/// `scripts/design-renders.sh` names (the scratch folder otherwise), for the critic and the cost report.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CorpusRowRenders {
    /// The rows with a conversation to show, each with the surface its render belongs to.
    nonisolated static let rows: [CorpusRowRender] = [DesignAppearance.light, .dark].flatMap { appearance in
        [
            CorpusRowRender(row: .aliceDirect, room: .aliceDirect, surface: "s8", state: "row-2-alice-direct", appearance: appearance),
            CorpusRowRender(row: .designReview, room: .designReview, surface: "s3", state: "row-4-design-review", appearance: appearance),
            CorpusRowRender(row: .glassExperiments, room: .glassExperiments, surface: "s8", state: "row-6-glass-experiments", appearance: appearance),
        ]
    }

    /// The row's conversation renders in its appearance as an sRGB picture of real content (many colours, no flat
    /// fill), with every visible medium answered, and with the room's own name or its other member's among the text and
    /// accessibility labels the window draws.
    @Test(arguments: CorpusRowRenders.rows)
    func corpusRowRendersInItsAppearance(_ render: CorpusRowRender) async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "corpus-rows")

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let manifest = try await DesignCorpus(scene: scene, session: session).seed([render.row])
            let room = try #require(manifest.rooms[render.room])
            session.show(room, anchor: .liveEnd, thread: .main)
            let key = try RenderKey(surface: render.surface, state: render.state, appearance: render.appearance)
            return [try await scene.render(RenderRequest(key: key), into: folder)]
        }

        // Assert
        #expect(run.value.count == 1)
        for output in run.value {
            let picture = PixelSummary(output.criticPixels)
            #expect(PNGPixels.isSRGB(output.png))
            #expect(picture.distinctColours > 64, "\(output.sidecar.render): \(picture)")
            #expect(picture.shareOfMostCommonColour < 0.95, "\(output.sidecar.render): \(picture)")
            #expect(output.sidecar.media == .ready)
            let drawn = output.sidecar.views.flatMap { view in view.textRuns.map(\.text) + [view.accessibility?.label].compactMap(\.self) }
            #expect(drawn.contains { $0.contains(render.expectedName) }, "\(output.sidecar.render): \(drawn)")
        }
    }
}

/// One corpus row's self-test render.
struct CorpusRowRender: Sendable, CustomTestStringConvertible {
    /// The row.
    let row: CorpusRow
    /// The room the window shows.
    let room: CorpusRoom
    /// The surface the render belongs to.
    let surface: String
    /// The render's state name.
    let state: String
    /// The appearance it renders in.
    let appearance: DesignAppearance

    /// The name the window must draw for the room: its own name, or the other member's for a DM.
    var expectedName: String {
        switch room {
        case .aliceDirect: CorpusPerson.alice.displayName
        case .designReview: "Design Review"
        case .glassExperiments: "Glass Experiments"
        default: ""
        }
    }

    /// The row and appearance, for the test report.
    var testDescription: String { "\(row.description) \(appearance.rawValue)" }
}
