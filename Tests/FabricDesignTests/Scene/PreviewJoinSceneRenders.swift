import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStrings
import FabricTestHarness
import FabricTestServer
import FabricUI
import Foundation
import Testing

extension FormsRenders {
    /// A real preview join in the assembled window (C-306: no state followed a preview's Join through a retry to its
    /// end with the sidebar and the account in view), light and dark: Ava's public room previewed through the window's
    /// own path, Join pressed and its request held ("Joining…" where the attempt's line goes); the server's first answer
    /// asking it to try again shortly (429), its retry held again; then the server refusing it for an account limit with
    /// its page, said at the place Join was pressed, with Learn More and no Join, the sidebar and the account beside it.
    @Test func aPreviewJoinRendersThroughARetryToItsRefusal() async throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "forms")
        let join = RequestPattern(.post, pathPrefix: "/_matrix/client/v3/join/")
        let limitLine = "You've reached a limit on example.org. This limit can be raised."

        // Act
        let run = try await DesignScene.run(seeding: ShellRenders.parts) { scene, corpus in
            let session = corpus.session
            let window = try #require(scene.composition.window)
            let world = scene.worlds.org
            let room = try await corpus.createRoom(by: .ava, ["name": "Open Studio", "topic": "Sketches anyone may join."])
            try await corpus.putState(as: .ava, in: room, type: "m.room.join_rules", content: ["join_rule": "public"])
            world.server.answerAlways(
                RequestPattern(.get, pathPrefix: "/_matrix/client/v1/room_summary/"),
                with: .response(
                    .ok([
                        "room_id": .string(room.rawValue), "name": "Open Studio", "topic": "Sketches anyone may join.", "num_joined_members": 1,
                        "join_rule": "public", "world_readable": false, "guest_can_join": false, "room_version": "11",
                    ])))
            world.server.hold(join)
            _ = session
            await scene.operate("scene.browse") { window.perform(.joinRoom) }
            let directory = try #require(window.directoryPage)
            let summary = PublicRoomSummary(
                id: room, name: UserText("Open Studio"), topic: UserText("Sketches anyone may join."), alias: nil, memberCount: 1,
                worldReadable: false, joinRule: .public)
            await scene.operate("scene.openPreview") { directory.openPreview?(summary) }
            do {
                try await scene.settle("the preview offering Join") {
                    guard let page = window.roomPreviewPage else {
                        return false
                    }
                    return !page.actionButton.isHiddenOrHasHiddenAncestor && page.actionButton.isEnabled
                }
            } catch {
                let shown = window.roomPreviewPage.map { "page shown, model \($0.model.state)" } ?? "no preview page"
                throw PreviewSceneFailure.joinNotOffered(shown, parked: world.server.parked.map(\.request.path), "\(error)")
            }
            let page = try #require(window.roomPreviewPage)
            await scene.operate("scene.join") { page.actionButton.performClick(nil) }
            try await scene.settle("the join held and the page joining") {
                world.server.parked.contains { $0.request.path.contains("/join/") } && !page.actionButton.isEnabled
            }
            var outputs: [(String, RenderOutput)] = []
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s16", state: "preview-join-joining", appearance: appearance)
                outputs.append(("joining", try await scene.render(RenderRequest(key: key), into: folder)))
            }
            let joins = world.server.exchanges(matching: join).count
            world.server.enqueue(
                .response(.json(status: 429, ["errcode": "M_LIMIT_EXCEEDED", "error": "Too many requests; try again shortly.", "retry_after_ms": 2000])),
                for: join)
            _ = world.server.release(join)
            world.server.hold(join)
            for _ in 0..<15 where world.server.exchanges(matching: join).count == joins {
                await scene.advance(by: .seconds(2))
            }
            do {
                try await scene.settle("the join's retry held") { world.server.exchanges(matching: join).count > joins }
            } catch {
                throw PreviewSceneFailure.joinNotOffered(
                    "no retry; the page says \(Self.texts(in: page.view)), model \(page.model.state), Join enabled \(page.actionButton.isEnabled)",
                    parked: world.server.parked.map(\.request.path), "\(error)")
            }
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s16", state: "preview-join-retrying", appearance: appearance)
                outputs.append(("retrying", try await scene.render(RenderRequest(key: key), into: folder)))
            }
            let refusal = ServerResponse.json(
                status: 403,
                [
                    "errcode": "M_USER_LIMIT_EXCEEDED", "error": "This account has joined as many rooms as its plan allows.",
                    "info_uri": "https://example.org/plans", "can_upgrade": true,
                ])
            world.server.enqueue(.response(refusal), for: join)
            _ = world.server.release(join)
            try await scene.settle("the refusal said at the Join") {
                Self.texts(in: page.view).contains { $0.contains("limit") }
            }
            for appearance in RenderSet.a.appearances {
                try await ShellRenders.appear(appearance, in: scene)
                let key = try RenderKey(surface: "s16", state: "preview-join-refused-limit", appearance: appearance)
                outputs.append(("refused", try await scene.render(RenderRequest(key: key), into: folder)))
            }
            let joinOffered = !page.actionButton.isHiddenOrHasHiddenAncestor
            await scene.operate("scene.closeBrowse") { page.close?() }
            return (outputs, joins, world.server.exchanges(matching: join).count, joinOffered)
        }

        // Assert
        let (outputs, first, total, joinOffered) = run.value
        #expect(outputs.count == 3 * RenderSet.a.appearances.count)
        #expect(first == 1 && total == 2, "joins sent: \(first), then \(total)")
        #expect(!joinOffered, "Join offered again after the limit refusal")
        for (state, output) in outputs {
            let words = RenderedText.texts(in: output.sidecar) + output.sidecar.views.compactMap { $0.accessibility?.label }
            #expect(RenderedText.contains("Open Studio", in: words), "\(state): \(words)")
            switch state {
            case "refused":
                #expect(RenderedText.contains(limitLine, in: words), "\(state): \(words)")
                #expect(RenderedText.contains(FormsCopy.learnMore, in: words), "\(state): \(words)")
            default:
                #expect(RenderedText.contains(L10n.timelineWaitingJoin(), in: words), "\(state): \(words)")
            }
        }
    }

    /// The text of every label under `view`.
    private static func texts(in view: NSView) -> [String] {
        view.subviews.flatMap { child in [(child as? NSTextField)?.stringValue].compactMap { $0 } + texts(in: child) }
    }
}

/// Why the preview's scene could not go on.
enum PreviewSceneFailure: Error {
    /// The preview offered no Join: what was shown, the requests parked at the world's server, and the settle's report.
    case joinNotOffered(String, parked: [String], String)
}
