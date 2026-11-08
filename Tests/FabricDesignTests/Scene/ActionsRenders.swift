import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Message actions, reactions, replies and threads (DESIGN.md 3.9, C49 to C54) rendered over the design corpus through
/// `DesignScene`: design-review around its thread root with the reaction pills and the replies bar; the hover bar over a
/// hovered message; the thread card open beside the conversation; and the live end with the rich reply's context and
/// quote; each in light and dark.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ActionsRenders {
    /// The corpus parts the renders seed: design-review's relations (the thread, the reactions, the edits and the rich
    /// reply) and its files.
    nonisolated static let parts: [CorpusPart] = [.designReview(.relations)]

    /// The conversation around the thread root, then the hover bar over the message with reactions, then the thread card
    /// open, light and dark: the pills, the replies bar and the hover bar's cells are drawn where the renders show them,
    /// and the thread card's timeline shows the root and its four replies.
    @Test func actionsRenderReactionsRepliesHoverBarAndThreadCard() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "actions")

        // Act
        let run = try await DesignScene.run { scene in
            let session = try await scene.signIn()
            let manifest = try await DesignCorpus(scene: scene, session: session).seed(parts: Self.parts)
            let room = try #require(manifest.rooms[.designReview])
            let root = try #require(Self.threadRoot(in: manifest))
            let reacted = try #require(Self.reactedMessage(in: manifest))
            await scene.show(room, at: .around(root), in: session)
            let window = try #require(scene.composition.window)
            var outputs: [RenderOutput] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s8", state: "reactions-and-replies", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                try await scene.settle("the conversation's rows") { window.timeline.displayed.contains { $0.id == .item(.event(reacted)) } }
                await scene.operate("scene.hover") {
                    Self.row(of: reacted, in: window.timeline)?.setHovering(true)
                }
                try await scene.settle("the hover bar") { !window.timeline.hoverBar.isHidden }
                let key = try RenderKey(surface: "s8", state: "hover-bar", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            await scene.operate("scene.unhover") {
                Self.row(of: reacted, in: window.timeline)?.setHovering(false)
            }
            let timelineKey = try #require(window.timeline.model?.key)
            await scene.operate("scene.openThread") {
                window.openThread(root, in: timelineKey)
            }
            try await scene.settle("the thread card's root and replies") {
                window.threadCard.timeline.displayed.contains { $0.id == .item(.event(root)) } && window.threadCard.timeline.displayed.count >= 5
            }
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s9", state: "thread-card", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            let threadRows = window.threadCard.timeline.displayed.count
            await scene.operate("scene.closeThread") {
                window.closeThread()
            }
            await scene.show(room, at: .liveEnd, in: session)
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s8", state: "rich-reply", appearance: appearance)
                outputs.append(try await scene.render(RenderRequest(key: key), into: folder))
            }
            _ = try DesignAudits.write(outputs, surface: "s9-actions", context: .other, into: folder)
            return ActionsRun(outputs: outputs, threadRows: threadRows)
        }

        // Assert
        #expect(run.value.outputs.count == 8)
        #expect(run.value.threadRows >= 5)
        for output in run.value.outputs {
            #expect(FileManager.default.fileExists(atPath: output.png.path))
            let parts = Set(output.sidecar.views.filter { $0.visibility == .shown }.compactMap(\.part))
            #expect(parts.contains(.repliesBar) || output.sidecar.render.state != "reactions-and-replies", "\(output.sidecar.render)")
            if output.sidecar.render.state == "hover-bar" {
                #expect(parts.contains(.hoverBar), "\(output.sidecar.render)")
            }
        }
    }

    /// The design-review thread root the corpus expects.
    static func threadRoot(in manifest: CorpusManifest) -> EventId? {
        for expectation in manifest.expectations[.designReview] ?? [] {
            if case .thread(let root, _) = expectation {
                return root
            }
        }
        return nil
    }

    /// The design-review message the corpus expects reactions on.
    static func reactedMessage(in manifest: CorpusManifest) -> EventId? {
        for expectation in manifest.expectations[.designReview] ?? [] {
            if case .reactions(let event, _) = expectation {
                return event
            }
        }
        return nil
    }

    /// The row view of `event` in `timeline`, when its row is on screen.
    static func row(of event: EventId, in timeline: TimelineViewController) -> TimelineRowView? {
        guard let index = timeline.displayed.firstIndex(where: { $0.id == .item(.event(event)) }) else {
            return nil
        }
        timeline.table.scrollRowToVisible(index)
        return timeline.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView
    }
}

/// What the actions run produced.
struct ActionsRun {
    /// The renders.
    let outputs: [RenderOutput]
    /// The rows the thread card's timeline showed.
    let threadRows: Int
}

