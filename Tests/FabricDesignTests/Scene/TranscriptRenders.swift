import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The transcript (DESIGN.md 3.8, C40 to C48) rendered over the design corpus through `DesignScene`, in light and dark
/// at 1440 x 900: Slack's message list of runs under one name and avatar with the time beside the name, day dividers
/// with their pill, system rows with their symbol, media under its file name line, reaction pills, the replies bar
/// and the status line under the newest own message.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TranscriptRenders {
    /// The conversations the transcript's renders show.
    nonisolated static let conversations: [TranscriptConversation] = [
        TranscriptConversation(parts: [.designReview(.conversation)], room: .designReview, anchor: .liveEnd, state: "design-review"),
        TranscriptConversation(parts: [.designReview(.relations)], room: .designReview, anchor: .aroundMostReacted, state: "design-review-relations"),
        TranscriptConversation(
            parts: [.designReview(.files)], room: .designReview, anchor: .around(.designReviewPhoto(0)), state: "design-review-media",
            media: [.designReviewPhoto(0)]),
        TranscriptConversation(
            parts: [.row(.aliceDirect)], room: .aliceDirect, anchor: .around(.alicePhoto), state: "alice-direct", media: [.avatar(.alice), .alicePhoto]),
        TranscriptConversation(parts: [.row(.bobDirect)], room: .bobDirect, anchor: .liveEnd, state: "bob-direct"),
        TranscriptConversation(parts: [.row(.undecryptable)], room: .designReview, anchor: .liveEnd, state: "design-review-undecryptable"),
        TranscriptConversation(parts: [.row(.glassExperiments)], room: .glassExperiments, anchor: .liveEnd, state: "glass-experiments"),
    ]

    /// Each conversation in light and dark: every render draws timeline rows, the room's own words and at least one
    /// run's avatar, and its sidecar and the transcript's findings are written.
    @Test(arguments: TranscriptRenders.conversations)
    func transcriptRendersTheConversation(_ conversation: TranscriptConversation) async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "transcript")

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let manifest = try await DesignCorpus(scene: scene, session: session).seed(parts: conversation.parts)
            await scene.show(try #require(manifest.rooms[conversation.room]), at: try conversation.anchor.timeline(in: manifest), in: session)
            var outputs: [RenderOutput] = []
            var avatars: [Bool] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s8", state: conversation.state, appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                avatars.append(Self.showsAnAvatar(in: try #require(scene.window)))
            }
            _ = try DesignAudits.write(outputs, surface: "s8-\(conversation.state)", context: .other, into: folder)
            return TranscriptRun(outputs: outputs, avatars: avatars, manifest: manifest, mediaReads: scene.mediaReads())
        }

        // Assert
        #expect(run.value.outputs.count == RenderSet.a.appearances.count)
        #expect(!run.value.avatars.contains(false), "no run shows its avatar")
        for output in run.value.outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            let problems = ConversationChecks.problems(
                of: output.sidecar, showing: conversation.room, media: conversation.media, manifest: run.value.manifest, reads: run.value.mediaReads)
            #expect(problems.isEmpty, "\(output.sidecar.render): \(problems)")
        }
    }

    /// Whether a shown timeline row of `window` draws a run's avatar.
    static func showsAnAvatar(in window: NSWindow) -> Bool {
        var pending: [NSView] = window.contentView.map { [$0] } ?? []
        while let view = pending.popLast() {
            if let row = view as? TimelineRowView, !row.isHiddenOrHasHiddenAncestor, row.showsAvatar {
                return true
            }
            pending += view.subviews
        }
        return false
    }
}

/// One conversation of the transcript's renders.
struct TranscriptConversation: Sendable, CustomTestStringConvertible {
    /// The parts the scene seeds.
    let parts: [CorpusPart]
    /// The room shown.
    let room: CorpusRoom
    /// Where the transcript opens.
    let anchor: CorpusAnchor
    /// The render's state name.
    let state: String
    /// The media the window must read to draw it there.
    var media: [CorpusMedia] = []

    /// The case, for the test report.
    var testDescription: String { state }
}

/// What a transcript run produced.
struct TranscriptRun {
    /// The renders.
    let outputs: [RenderOutput]
    /// Whether each render showed a run's avatar.
    let avatars: [Bool]
    /// The corpus's manifest.
    let manifest: CorpusManifest
    /// The media the window read.
    let mediaReads: [MediaRead]
}
