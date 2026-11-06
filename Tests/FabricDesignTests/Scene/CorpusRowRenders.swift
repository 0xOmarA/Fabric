import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The harness's self-test renders (DESIGN.md 4.3, W14.17's row): each corpus row the corpus builds with a room the
/// window can show, seeded alone (with the rows it builds on) in a scene of its own and shown in today's main window,
/// rendered in light and in dark (one case per row) into the run folder `scripts/design-renders.sh` names (the scratch
/// folder otherwise), for the critic and the cost report. Row 1 is in every render (the cast), row 14's room is only
/// in the directory, and the rows `DesignCorpus.owedRows` names wait for what it says.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct CorpusRowRenders {
    /// The rows with a conversation to show, each with the surface its renders belong to.
    nonisolated static let rows: [CorpusRowRender] = [
        CorpusRowRender(row: .aliceDirect, room: .aliceDirect, surface: "s8", state: "row-2-alice-direct"),
        CorpusRowRender(row: .bobDirect, room: .bobDirect, surface: "s8", state: "row-3-bob-direct"),
        CorpusRowRender(row: .designReview, room: .designReview, surface: "s3", state: "row-4-design-review"),
        CorpusRowRender(row: .polls, room: .designReview, surface: "s8", state: "row-5-polls"),
        CorpusRowRender(row: .glassExperiments, room: .glassExperiments, surface: "s8", state: "row-6-glass-experiments"),
        CorpusRowRender(row: .community, room: .community, surface: "s8", state: "row-7-community"),
        CorpusRowRender(row: .spaces, room: .researchRoom(0), surface: "s4", state: "row-8-spaces"),
        CorpusRowRender(row: .invites, room: .bookClub, surface: "s5", state: "row-9-invites"),
        CorpusRowRender(row: .accountData, room: .designReview, surface: "s8", state: "row-11-account-data"),
        CorpusRowRender(row: .upgrade, room: .oldProject, surface: "s8", state: "row-12-upgrade"),
        CorpusRowRender(row: .announcements, room: .announcements, surface: "s8", state: "row-13-announcements"),
        CorpusRowRender(row: .undecryptable, room: .designReview, surface: "s8", state: "row-15-undecryptable"),
        CorpusRowRender(row: .heldRooms, room: .oldOffice, surface: "s15", state: "row-22-held-rooms"),
    ]

    /// The row's conversation renders in light and in dark as sRGB pictures of real content (many colours, no flat
    /// fill), with every visible medium answered, and with the room's own name or its other member's among the text and
    /// accessibility labels the window draws.
    @Test(arguments: CorpusRowRenders.rows)
    func corpusRowRendersInBothAppearances(_ render: CorpusRowRender) async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "corpus-rows")

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let manifest = try await DesignCorpus(scene: scene, session: session).seed([render.row])
            let room = try #require(manifest.rooms[render.room])
            if render.opensRoom {
                session.show(room, anchor: .liveEnd, thread: .main)
            }
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: render.surface, state: render.state, appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            return outputs
        }

        // Assert
        #expect(run.value.map(\.sidecar.render.appearance) == RenderSet.a.appearances)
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

    /// Whether the render opens the room; an invitation is shown as its row in the list, since opening it shows the
    /// invitation's preview, which is not a conversation (row 9).
    var opensRoom: Bool {
        room != .bookClub
    }

    /// The name the window must draw for the room: its own name, or the other member's for a DM.
    var expectedName: String {
        switch room {
        case .aliceDirect: CorpusPerson.alice.displayName
        case .bobDirect: CorpusPerson.bob.displayName
        case .designReview: "Design Review"
        case .glassExperiments: "Glass Experiments"
        case .community: "Fabric Community"
        case .researchRoom: "Interviews"
        case .bookClub: "Book Club"
        case .oldProject: "Old Project"
        case .announcements: "Announcements"
        case .oldOffice: "Old Office"
        default: "\(room)"
        }
    }

    /// The row, for the test report.
    var testDescription: String { row.description }
}
