import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStrings
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The conversation header's Threads tab in the production main window over the design corpus (DESIGN.md C54, the
/// owner's report of 2026-11-17 that the tab did not look or work like Slack's Threads view): Design Review's thread,
/// Ava's root with four replies, shows as one card holding the root and Priya's newest reply as the conversation's own
/// rows with "Show 3 more replies" between them. Each appearance of
/// set A renders beside its sidecar; the light one is also written side by side with Slack's Threads view
/// (`threads/028`), and the audits of DESIGN.md 5.5 run over the renders.
@MainActor
@Suite(.serialized, .scratchDirectory, .designTemplates([.seeded(ThreadsTabTemplate.recipe), .seeded(ThreadsTabTemplate.emptyRecipe)]))
struct ThreadsTabRenders {
    /// What the cases seed.
    nonisolated static let recipe = ThreadsTabTemplate.recipe
    /// The start of the root's words (its text runs end at the apostrophe that follows).
    static let rootWords = "Thread: which symbols go in the header"
    /// The newest reply's words.
    static let newestReplyWords = "Late to this: +1 on the overflow menu."
    /// The link to the replies the card does not show.
    static let moreWords = "Show 3 more replies"
    /// Slack's Threads view with one thread card, under `.build/design-refs/slack/` of the main checkout.
    static let reference = "threads/028-threads-view-thread-card-light.png"
    /// Slack's empty Threads list (Activity's Threads tab, dark), the empty state's reference.
    static let emptyReference = "threads/040-activity-threads-tab-empty-dark.png"

    /// Each appearance of set A renders the window with the Threads tab chosen: one card, the root above "Show 3 more
    /// replies" above the newest reply, both drawn by `TimelineRowView`; the audits'
    /// findings are written beside the renders and the light render beside Slack's.
    @Test func threadsTabRendersOneCardPerThreadInLightAndDark() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "threads-tab")

        // Act
        let run = try await DesignScene.run(seeding: Self.recipe) { scene, corpus in
            let session = corpus.session
            let room = try #require(corpus.manifest.rooms[.designReview])
            await scene.show(room, in: session)
            let window = try #require(scene.composition.window)
            try await scene.settle("the Design Review header") { window.header.content?.conversation == room.rawValue }
            window.header.select(.threads)
            try await scene.settle("the thread's card with its root and newest reply drawn") {
                guard let tab = window.threadsTab else {
                    return false
                }
                let rows = tab.rows.indices.filter { tab.rows[$0].item != nil }.map { tab.table.rowView(atRow: $0, makeIfNecessary: false) as? TimelineRowView }
                return rows.count >= 2 && rows.allSatisfy { !($0?.drawnLines.isEmpty ?? true) }
            }
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s3", state: "design-review-threads", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            return outputs
        }
        let outputs = run.value
        _ = try DesignAudits.write(outputs, surface: "threads-tab", context: .other, into: folder)
        let reference = DesignPaths.mainCheckout(of: DesignRepository.root).appending(path: ".build/design-refs/slack/\(Self.reference)")
        let referenced = FileManager.default.fileExists(atPath: reference.path(percentEncoded: false))
        if referenced, let light = outputs.first {
            let sideBySide = light.png.deletingLastPathComponent().appending(path: "design-review-threads.side-by-side.png")
            try SideBySide.write(reference: reference, render: light.png, to: sideBySide)
        }

        // Assert
        #expect(outputs.count == RenderSet.a.appearances.count)
        for output in outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path) && FileManager.default.fileExists(atPath: output.sidecarURL.path))
            let views = output.sidecar.views
            func top(of words: String) -> Double? {
                views.first { view in view.textRuns.contains { $0.text.contains(words) } }?.frame.y
            }
            let root = top(of: Self.rootWords), more = top(of: Self.moreWords), newest = top(of: Self.newestReplyWords)
            #expect(root != nil && more != nil && newest != nil, "\(output.sidecar.render): root \(String(describing: root)), more \(String(describing: more)), newest \(String(describing: newest))")
            if let root, let more, let newest {
                #expect(root < more && more < newest, "\(output.sidecar.render): \(root), \(more), \(newest)")
            }
            let rows = views.filter { $0.className.hasSuffix(".TimelineRowView") }
            #expect(rows.count >= 2, "\(output.sidecar.render): \(rows.count) conversation rows")
        }
    }

    /// Glass Experiments has no thread: each appearance of set A renders the tab's empty state as Slack's `threads/040`
    /// (C38's emoji state), 🧵 above the line, both centred in the tab; the dark render, as 040 is dark, is written
    /// beside Slack's, and the audits of DESIGN.md 5.5 run over the renders.
    @Test func threadsTabEmptyStateRendersAsSlacksInLightAndDark() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "threads-tab-empty")

        // Act
        let run = try await DesignScene.run(seeding: ThreadsTabTemplate.emptyRecipe) { scene, corpus in
            let room = try #require(corpus.manifest.rooms[.glassExperiments])
            await scene.show(room, in: corpus.session)
            let window = try #require(scene.composition.window)
            try await scene.settle("the Glass Experiments header") { window.header.content?.conversation == room.rawValue }
            window.header.select(.threads)
            try await scene.settle("the Threads tab's empty state") { window.threadsTab?.emptyState != nil }
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                let key = try RenderKey(surface: "s3", state: "glass-experiments-threads-empty", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            return outputs
        }
        let outputs = run.value
        _ = try DesignAudits.write(outputs, surface: "threads-tab-empty", context: .other, into: folder)
        let reference = DesignPaths.mainCheckout(of: DesignRepository.root).appending(path: ".build/design-refs/slack/\(Self.emptyReference)")
        if FileManager.default.fileExists(atPath: reference.path(percentEncoded: false)),
            let dark = outputs.first(where: { $0.png.lastPathComponent.contains(".dark.") })
        {
            let sideBySide = dark.png.deletingLastPathComponent().appending(path: "glass-experiments-threads-empty.side-by-side.png")
            try SideBySide.write(reference: reference, render: dark.png, to: sideBySide)
        }

        // Assert
        #expect(outputs.count == RenderSet.a.appearances.count)
        for output in outputs {
            let views = output.sidecar.views
            let line = views.first { view in view.textRuns.contains { $0.text.contains(L10n.threadsTabEmptyLine()) } }
            let emoji = views.first { view in view.textRuns.contains { $0.text.contains(L10n.threadsTabEmptyEmoji()) } }
            #expect(line != nil && emoji != nil, "\(output.sidecar.render): line \(String(describing: line?.frame)), emoji \(String(describing: emoji?.frame))")
            if let line, let emoji {
                #expect(emoji.frame.y < line.frame.y, "\(output.sidecar.render): the emoji is not above the line")
            }
        }
    }
}

/// The template `ThreadsTabRenders`' cases clone (named apart from the suite, whose `@Suite` traits cannot read the
/// suite's own members).
enum ThreadsTabTemplate {
    /// Design Review with its relations, among them Ava's thread with four replies.
    nonisolated static let recipe = CorpusRecipe(parts: [.designReview(.relations)])
    /// Glass Experiments, a room with messages and no thread, for the empty state.
    nonisolated static let emptyRecipe = CorpusRecipe(parts: [.row(.glassExperiments)])
}
