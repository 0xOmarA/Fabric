import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import FabricUI
import Foundation
import Testing

/// The assembled main window (DESIGN.md 3.3 to 3.11): the window frame with the real sidebar, the real conversation
/// view and the real message box in one render, over a corpus with a full sidebar, in light and dark. Design Review
/// with its conversation, Alice Chen's direct conversation, Design Review with its thread open beside it, and Design
/// Review's message box with text typed in it. Every render shows the list's rows, the conversation's table with the
/// room's own words and the message box at the card's foot; the thread's render shows the side card with the thread's
/// rows.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AssembledWindowRenders {
    /// The corpus parts: Design Review's conversation with its thread and reactions, the direct conversations, the
    /// rooms, spaces, invitations, tags and Low Priority the sidebar lists.
    nonisolated static let parts: [CorpusPart] = [
        .designReview(.relations), .row(.aliceDirect), .row(.bobDirect), .row(.glassExperiments), .row(.community), .row(.spaces), .row(.invites),
        .row(.tags), .row(.announcements),
    ]

    /// The words typed into the message box.
    static let typed = "I'll post the dark captures after lunch, then we can go through the header spacing together"

    /// The window's states, each rendered in light and dark into one folder, each render showing the real list, the
    /// real conversation and the real message box (the thread's with the side card's rows as well).
    @Test func assembledWindowRendersItsStatesWithTheRealParts() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "window-int")

        // Act
        let run = try await DesignScene.run(seeding: Self.parts, beforeLaunch: { scene in
            Self.present([(CorpusPerson.alice.userID, "online")], on: scene.worlds.org.server)
        }) { scene, corpus in
            let session = corpus.session
            let manifest = corpus.manifest
            let designReview = try #require(manifest.rooms[.designReview])
            let alice = try #require(manifest.rooms[.aliceDirect])
            let root = try #require(ActionsRenders.threadRoot(in: manifest))
            let window = try #require(scene.composition.window)
            var renders: [AssembledWindowRender] = []

            await scene.show(designReview, in: session)
            try await scene.settle("design-review's message box") { window.pane.composer != nil }
            renders += try await Self.renderBoth("design-review", room: .designReview, in: scene, window: window, into: folder)

            await scene.show(alice, in: session)
            try await scene.settle("alice's message box") { window.pane.composer != nil }
            renders += try await Self.renderBoth("alice-direct", room: .aliceDirect, in: scene, window: window, into: folder)

            await scene.show(designReview, at: .around(root), in: session)
            try await scene.settle("design-review's message box") { window.pane.composer != nil }
            let timelineKey = try #require(window.timeline.model?.key)
            await scene.operate("scene.openThread") { window.openThread(root, in: timelineKey) }
            try await scene.settle("the thread card's root and replies, each message with its text") {
                TimelineItem.contains(row: .item(.event(root)), in: window.threadCard.timeline.displayed) && window.threadCard.timeline.displayed.count >= 5
                    && Self.messagesShowTheirText(in: window.threadCard.timeline)
            }
            renders += try await Self.renderBoth("design-review-thread", room: .designReview, in: scene, window: window, into: folder)
            await scene.operate("scene.closeThread") { window.closeThread() }

            await scene.show(designReview, in: session)
            try await scene.settle("design-review's message box") { window.pane.composer != nil }
            await ComposerRenders.type(Self.typed, in: scene, window: window)
            renders += try await Self.renderBoth("composer-text", room: .designReview, in: scene, window: window, into: folder)
            _ = try DesignAudits.write(renders.map(\.output), surface: "s3-assembled", context: .other, into: folder)
            return AssembledWindowRun(renders: renders, manifest: manifest)
        }

        // Assert
        #expect(run.value.renders.count == 8)
        for render in run.value.renders {
            let problems = Self.problems(of: render)
            #expect(problems.isEmpty, "\(render.output.sidecar.render): \(problems)")
        }
    }

    /// Every `/sync` of `server` from now on reports each user's presence (`online`, `unavailable`), as a homeserver's
    /// top-level `presence`.
    static func present(_ users: [(String, String)], on server: MemoryHomeserver) {
        let events: [JSONValue] = users.map { user, state in
            ["type": "m.presence", "sender": .string(user), "content": ["presence": .string(state), "currently_active": .bool(state == "online"), "last_active_ago": 0]]
        }
        server.shape(RequestPattern(.get, pathPrefix: "/_matrix/client/v3/sync"), .setting(JSONPath(.key("presence")), ["events": .array(events)]))
    }

    /// Whether every loaded message row of `timeline` shows its text: a render taken before a row's lines arrive
    /// would show it with an empty body.
    static func messagesShowTheirText(in timeline: TimelineViewController) -> Bool {
        var shown = true
        timeline.table.enumerateAvailableRowViews { view, _ in
            if let row = view as? TimelineRowView, let item = row.item, [.message, .echo, .roomChange].contains(TimelineRowMetrics.kind(of: item)),
                row.textView.text == nil
            {
                shown = false
            }
        }
        return shown
    }

    /// Renders the window in light and dark as `state`, noting what the message box and the side card held.
    static func renderBoth(
        _ state: String, room: CorpusRoom, in scene: DesignScene, window: MainWindowController, into folder: RenderRunFolder
    ) async throws -> [AssembledWindowRender] {
        var renders: [AssembledWindowRender] = []
        for appearance in RenderSet.a.appearances {
            try await ShellRenders.appear(appearance, in: scene)
            let key = try RenderKey(surface: "s3", state: "assembled-\(state)", appearance: appearance)
            let output = try await scene.render(RenderRequest(key: key), into: folder)
            renders.append(
                AssembledWindowRender(
                    state: state, room: room, output: output, typed: window.pane.composer?.textView.string ?? "",
                    threadRows: window.threadCard.timeline.displayed.count, threadText: Self.messagesShowTheirText(in: window.threadCard.timeline)))
        }
        return renders
    }

    /// What `render` fails to show of the assembled window: the list's rows, the conversation table,
    /// the message box (holding the typed words in the composer state), and the side card in the thread state.
    static func problems(of render: AssembledWindowRender) -> [String] {
        let sidecar = render.output.sidecar
        var problems: [String] = []
        if RenderedTranscript.listRows(in: sidecar).isEmpty {
            problems.append("the list pane shows no rows")
        }
        if RenderedTranscript.table(in: sidecar) == nil {
            problems.append("no conversation table is shown")
        }
        let shown = Set(sidecar.views.filter { $0.visibility == .shown }.compactMap(\.part))
        if !shown.contains(.composer) {
            problems.append("no message box is shown")
        }
        if render.state == "composer-text", render.typed != typed {
            problems.append("the message box holds \(render.typed.debugDescription)")
        }
        if render.state == "design-review-thread" {
            if !shown.contains(.rightCard) {
                problems.append("no side card is shown")
            }
            if render.threadRows < 5 {
                problems.append("the thread shows \(render.threadRows) rows")
            }
            if !render.threadText {
                problems.append("a thread reply shows no text")
            }
        }
        return problems
    }
}

/// One render of the assembled window.
struct AssembledWindowRender {
    /// The state rendered.
    let state: String
    /// The conversation shown.
    let room: CorpusRoom
    /// The render.
    let output: RenderOutput
    /// The text in the message box at the render.
    let typed: String
    /// The rows the thread card's timeline showed at the render.
    let threadRows: Int
    /// Whether every loaded message row of the thread card showed its text at the render.
    let threadText: Bool
}

/// What the assembled window's run produced.
struct AssembledWindowRun {
    /// The renders.
    let renders: [AssembledWindowRender]
    /// What the corpus seeded.
    let manifest: CorpusManifest
}
