import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The production main window over the design corpus, rendered with its sidecars, every sidecar and pixel audit of
/// DESIGN.md 5.5: the harness proven end to end on the deterministic scene before the redrawn shell exists. The window
/// predates revision 3, so its audits report findings; the test checks that every render shows what it is of (the shown
/// room's rows, words, name and media, or with nothing selected the list alone), and that every sidecar and findings
/// file is written.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MainWindowRenders {
    /// The corpus's conversations (every built row whose room the window shows as a conversation), each with the state
    /// name of its render and the media its room shows, and the window with nothing selected.
    nonisolated static let conversations: [MainWindowConversation] = [
        MainWindowConversation(
            parts: [.row(.aliceDirect)], shown: .room(.aliceDirect, media: [.avatar(.alice), .alicePhoto], at: .around(.alicePhoto)), state: "alice-direct"),
        MainWindowConversation(parts: [.row(.bobDirect)], shown: .room(.bobDirect, media: []), state: "bob-direct"),
        // Shown at its first photo, the window reads the photos within two screens of the viewport (ES 1.8.5): the
        // first five between the revision 3 shell's 78 pt header and Slack's message box with its formatting bar (118 pt
        // with its margins, which takes the viewport 74 pt more than the one-row box did); the sixth lies further down.
        MainWindowConversation(
            parts: [.designReview(.files)], shown: .room(.designReview, media: (0..<5).map(CorpusMedia.designReviewPhoto), at: .around(.designReviewPhoto(0))),
            state: "design-review"),
        MainWindowConversation(parts: [.row(.glassExperiments)], shown: .room(.glassExperiments, media: []), state: "glass-experiments"),
        MainWindowConversation(parts: [.row(.community)], shown: .room(.community, media: []), state: "community"),
        MainWindowConversation(parts: [.row(.announcements)], shown: .room(.announcements, media: []), state: "announcements"),
        MainWindowConversation(parts: [.row(.upgrade)], shown: .room(.oldProject, media: []), state: "old-project"),
        MainWindowConversation(
            parts: [.row(.glassExperiments), .row(.announcements)], shown: .nothing(listing: [.glassExperiments, .announcements]), state: "no-selection"),
    ]

    /// Each case renders in light and dark at 1440 x 900 (set A) through `DesignScene`, each PNG beside its sidecar; a
    /// conversation's renders have timeline rows, the room's own words among them, its name drawn and each medium it
    /// holds read by its own ID and answered 200; with nothing selected, the window has no timeline table and the list
    /// pane shows its rows. The audits of its renders are written to `findings/s3-<state>.json`.
    @Test(arguments: MainWindowRenders.conversations)
    func mainWindowRendersTheCorpusWithAudits(_ conversation: MainWindowConversation) async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "main-window")

        // Act
        let run = try await DesignScene.run(seeding: conversation.parts) { scene, corpus in
            let session = corpus.session
            let manifest = corpus.manifest
            var outputs: [RenderOutput] = []
            if case .room(let shown, _, let anchor) = conversation.shown {
                await scene.show(try #require(manifest.rooms[shown]), at: try anchor.timeline(in: manifest), in: session)
            }
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s3", state: conversation.state, appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            _ = try DesignAudits.write(outputs, surface: "s3-\(conversation.state)", context: .other, into: folder)
            return MainWindowRun(outputs: outputs, manifest: manifest, mediaReads: scene.mediaReads(), interest: scene.mediaInterestReport())
        }

        // Assert
        let outputs = run.value.outputs
        #expect(outputs.count == RenderSet.a.appearances.count)
        #expect(outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.png.path) && FileManager.default.fileExists(atPath: $0.sidecarURL.path) })
        #expect(run.value.mediaReads.allSatisfy { $0.answer == .answered(200) }, "\(run.value.mediaReads)")
        for output in outputs {
            let problems = conversation.shown.problems(of: output.sidecar, manifest: run.value.manifest, reads: run.value.mediaReads)
            #expect(problems.isEmpty, "\(output.sidecar.render): \(problems); media interest \(run.value.interest)")
        }
        #expect(FileManager.default.fileExists(atPath: folder.url.appending(path: "findings/s3-\(conversation.state).json").path))
    }
}

/// One case of the main window's run: the corpus parts its scene seeds, what the window shows, and the render's state
/// name.
struct MainWindowConversation: Sendable, CustomTestStringConvertible {
    /// The parts the scene seeds.
    let parts: [CorpusPart]
    /// What the window shows.
    let shown: MainWindowShows
    /// The render's state name.
    let state: String

    /// The case, for the test report.
    var testDescription: String { state }
}

/// What a main-window render shows.
enum MainWindowShows: Sendable {
    /// The corpus room opened as the conversation at `at`, with the media the window must read to draw it there.
    case room(CorpusRoom, media: [CorpusMedia], at: CorpusAnchor = .liveEnd)
    /// Nothing selected: the list pane shows these rooms, and no conversation is open.
    case nothing(listing: [CorpusRoom])

    /// What is wrong with `sidecar` as a render of this: empty when it shows it.
    func problems(of sidecar: RenderSidecar, manifest: CorpusManifest, reads: [MediaRead]) -> [String] {
        switch self {
        case .room(let room, let media, _):
            return ConversationChecks.problems(of: sidecar, showing: room, media: media, manifest: manifest, reads: reads)
        case .nothing(let listing):
            var problems: [String] = []
            if RenderedTranscript.table(in: sidecar) != nil {
                problems.append("a timeline table is shown")
            }
            let rows = RenderedTranscript.listRows(in: sidecar)
            for room in listing where !rows.contains(where: { $0.contains(CorpusRoomText.name(of: room)) }) {
                problems.append("the list pane has no row for \(CorpusRoomText.name(of: room)): \(rows)")
            }
            return problems
        }
    }
}

/// What the main window's run produced.
struct MainWindowRun {
    /// The renders.
    let outputs: [RenderOutput]
    /// What the corpus seeded.
    let manifest: CorpusManifest
    /// The media reads.
    let mediaReads: [MediaRead]
    /// The window's media interest after the renders.
    let interest: String
}
