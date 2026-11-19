import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The transcript (DESIGN.md 3.8, C40 to C47) rendered over the design corpus through `DesignScene`, in light and dark
/// at 1440 x 900: Slack's message list of runs under one name and avatar with the time beside the name, day dividers
/// with their pill, system rows with their symbol, media under its file name line, reaction pills and the replies bar,
/// with nothing under a sent or read message.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TranscriptRenders {
    /// The conversations the transcript's renders show.
    nonisolated static let conversations: [TranscriptConversation] = [
        TranscriptConversation(parts: [.designReview(.conversation)], room: .designReview, anchor: .liveEnd, state: "design-review"),
        TranscriptConversation(parts: [.designReview(.relations)], room: .designReview, anchor: .threadRoot, state: "design-review-relations"),
        TranscriptConversation(
            parts: [.designReview(.files)], room: .designReview, anchor: .around(.designReviewPhoto(0)), state: "design-review-media",
            media: [.designReviewPhoto(0)]),
        TranscriptConversation(
            parts: [.row(.aliceDirect)], room: .aliceDirect, anchor: .around(.alicePhoto), state: "alice-direct", media: [.avatar(.alice), .alicePhoto]),
        TranscriptConversation(parts: [.row(.bobDirect)], room: .bobDirect, anchor: .liveEnd, state: "bob-direct"),
        TranscriptConversation(parts: [.row(.undecryptable)], room: .designReview, anchor: .liveEnd, state: "design-review-undecryptable"),
        TranscriptConversation(parts: [.row(.glassExperiments)], room: .glassExperiments, anchor: .liveEnd, state: "glass-experiments"),
        // The authenticity warning's case: Design Review with people who never publish a cross-signing identity, so each
        // of their messages draws the quiet shield after its time and starts a run of its own.
        TranscriptConversation(
            parts: [.designReview(.conversation)], room: .designReview, anchor: .liveEnd, state: "design-review-unverified", senders: .identityless),
    ]

    /// Each conversation in light and dark: every render draws timeline rows, the room's own words and at least one
    /// run's avatar, and its sidecar and the transcript's findings are written. Each row draws at most one shield.
    /// The verified cast leaves at most one warned row, from Priya's unsigned laptop. Identityless senders warn on
    /// multiple rows.
    @Test(arguments: TranscriptRenders.conversations)
    func transcriptRendersTheConversation(_ conversation: TranscriptConversation) async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "transcript")

        // Act
        let run = try await DesignScene.run(seeding: CorpusRecipe(parts: conversation.parts, senders: conversation.senders)) { scene, corpus in
            let session = corpus.session
            let manifest = corpus.manifest
            await scene.show(try #require(manifest.rooms[conversation.room]), at: try conversation.anchor.timeline(in: manifest), in: session)
            var outputs: [RenderOutput] = []
            var avatars: [Bool] = []
            var shields: [[Int]] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s8", state: conversation.state, appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                avatars.append(Self.showsAnAvatar(in: try #require(scene.window)))
                shields.append(Self.shieldsByRow(in: try #require(scene.window)))
            }
            _ = try DesignAudits.write(outputs, surface: "s8-\(conversation.state)", context: .other, into: folder)
            return TranscriptRun(outputs: outputs, avatars: avatars, shields: shields, manifest: manifest, mediaReads: scene.mediaReads())
        }

        // Assert
        #expect(run.value.outputs.count == RenderSet.a.appearances.count)
        #expect(!run.value.avatars.contains(false), "no run shows its avatar")
        #expect(run.value.shields.flatMap { $0 }.allSatisfy { $0 <= 1 }, "more than one shield on a row: \(run.value.shields)")
        let warnedRows = run.value.shields.map { $0.filter { $0 > 0 }.count }
        switch conversation.senders {
        case .verified:
            #expect(warnedRows.allSatisfy { $0 <= 1 }, "shields on ordinary senders: \(warnedRows)")
        case .crossSigned, .identityless:
            #expect(warnedRows.allSatisfy { $0 > 1 }, "the unverified senders draw no warning: \(warnedRows)")
        }
        for output in run.value.outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            let problems = ConversationChecks.problems(
                of: output.sidecar, showing: conversation.room, media: conversation.media, manifest: run.value.manifest, reads: run.value.mediaReads)
            #expect(problems.isEmpty, "\(output.sidecar.render): \(problems)")
        }
    }

    /// A short conversation, Bob's direct one of three messages, opened at its end: its rows sit at the foot of the list
    /// above the composer, as Slack's do (`states/066`, a new direct conversation with two messages under its intro),
    /// light and dark, each written beside Slack's capture when it is on this Mac. Every render draws the conversation's
    /// rows with nothing the room does not hold.
    @Test func aShortConversationSitsAtTheFootBesideSlacks() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "transcript-short")
        let conversation = TranscriptConversation(parts: [.row(.bobDirect)], room: .bobDirect, anchor: .liveEnd, state: "bob-direct-short")

        // Act
        let run = try await DesignScene.run(seeding: CorpusRecipe(parts: conversation.parts, senders: conversation.senders)) { scene, corpus in
            let manifest = corpus.manifest
            await scene.show(try #require(manifest.rooms[conversation.room]), at: try conversation.anchor.timeline(in: manifest), in: corpus.session)
            var outputs: [RenderOutput] = []
            var pairs: [URL?] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s8", state: conversation.state, appearance: appearance)
                let output = try await scene.render(RenderRequest(key: key), into: folder)
                outputs.append(output)
                pairs.append(
                    try CallReplica.sideBySide(
                        output,
                        reference: appearance == .light
                            ? "states/066-empty-dm-just-between-you-light.jpg" : "states/068-empty-dm-invited-member-dark.jpg"))
            }
            return (outputs, pairs, manifest, scene.mediaReads())
        }

        // Assert
        let (outputs, pairs, manifest, reads) = run.value
        #expect(outputs.count == RenderSet.a.appearances.count)
        for output in outputs {
            let problems = ConversationChecks.problems(of: output.sidecar, showing: conversation.room, media: [], manifest: manifest, reads: reads)
            #expect(problems.isEmpty, "\(output.sidecar.render): \(problems)")
        }
        #expect(pairs.compactMap(\.self).allSatisfy { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) })
    }

    /// The foot of a conversation at its end with the composer's strip about unverified devices above the message box
    /// (owner's report 2026-11-16, "I keep trying to scroll down and I can't"), in light and dark: the newest message
    /// shows whole above the strip, 10 pt clear of the box, as at any other time. The corpus's room has no unverified
    /// device, so its own statement is quiet: the strip is set for each render, after the appearance's frames.
    @Test func conversationFootWithTheUnverifiedDevicesStrip() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "transcript")
        let conversation = Self.conversations[0]
        let trust = try ConversationTrust(
            changed: [],
            unsigned: ["Priya", "Noor", "Mateo", "Ines", "Kenji"].enumerated().map {
                UnsignedDevicesOwner(user: try UserId("@unverified\($0.offset):fabric.test"), name: UserText($0.element), devices: 1)
            })

        // Act
        let run = try await DesignScene.run(seeding: CorpusRecipe(parts: conversation.parts, senders: conversation.senders)) { scene, corpus in
            let manifest = corpus.manifest
            await scene.show(try #require(manifest.rooms[conversation.room]), at: try conversation.anchor.timeline(in: manifest), in: corpus.session)
            let main = try #require(scene.composition.window)
            var outputs: [RenderOutput] = []
            var clearances: [CGFloat] = []
            var shown: [Bool] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                main.pane.composerSurface.showTrust(trust)
                main.window?.contentView?.layoutSubtreeIfNeeded()
                shown.append(!main.pane.composerSurface.trustRow.isHidden)
                let key = try RenderKey(surface: "s8", state: "design-review-unverified-strip", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
                let table = main.timeline.table
                let newest = table.convert(table.rect(ofRow: table.numberOfRows - 1), to: nil)
                let strip = main.pane.composerSurface.trustRow
                clearances.append(newest.minY - strip.convert(strip.bounds, to: nil).maxY)
            }
            return (outputs: outputs, clearances: clearances, stripShown: shown)
        }

        let stripShown = run.value.stripShown
        let clearances = run.value.clearances
        let pictures = run.value.outputs.map(\.png.path)

        // Assert
        #expect(stripShown == Array(repeating: true, count: RenderSet.a.appearances.count))
        #expect(pictures.count == RenderSet.a.appearances.count)
        #expect(clearances.allSatisfy { $0 >= 0 }, "the newest row lies above the strip: \(clearances)")
        #expect(pictures.allSatisfy { FileManager.default.fileExists(atPath: $0) })
    }

    /// How many authenticity shields each shown timeline row of `window` draws.
    static func shieldsByRow(in window: NSWindow) -> [Int] {
        var counts: [Int] = []
        var pending: [NSView] = window.contentView.map { [$0] } ?? []
        while let view = pending.popLast() {
            if let row = view as? TimelineRowView, !row.isHiddenOrHasHiddenAncestor {
                counts.append(row.drawnMarks.count { mark in
                    switch mark.shape {
                    case .symbol(.exclamationmarkShield, _, _, _), .symbol(.shieldSlash, _, _, _): true
                    default: false
                    }
                })
            }
            pending += view.subviews
        }
        return counts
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
    /// How the corpus's people establish their identities.
    var senders = CorpusSenders.verified

    /// The case, for the test report.
    var testDescription: String { state }
}

/// What a transcript run produced.
struct TranscriptRun {
    /// The renders.
    let outputs: [RenderOutput]
    /// Whether each render showed a run's avatar.
    let avatars: [Bool]
    /// The number of shields on each shown row of each render.
    let shields: [[Int]]
    /// The corpus's manifest.
    let manifest: CorpusManifest
    /// The media the window read.
    let mediaReads: [MediaRead]
}
