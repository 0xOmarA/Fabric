import AppKit
import FabricComponents
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The hover's "where would a click land" (`windowHit(at:)`) answers in the app's real main window as the window's own
/// hit test does: the window's content view there is flipped (`FieldView`), which the test windows' content never is,
/// and a point converted into it once landed a mirrored point's view. On both halves of the hover bar the answer is a
/// view inside the bar, and at the middle of each sidebar row a view inside the room list's table.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RealWindowHitTests {
    @Test func hitTestAnswersForTheBarAndTheSidebarRowsInTheRealWindow() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        _ = try await scene.signIn()
        let room = "!hit:fabric.test"
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.settle { scene.syncParked(from: nil) }
        #expect(scene.answerSync(from: nil, with: try AppScene.syncResponse(next: "s0", room: room, messages: ["hello", "second", "third"], joining: true)))
        await scene.settle { scene.syncParked(from: "s0") }
        let controller = try #require(composition.window)
        let session = try #require(controller.session)
        let roomId = try RoomId(room)
        await scene.settled { session.open(roomId, origin: .keyboard) }
        await scene.settle { controller.timeline.displayed.count >= 3 }
        let window = try #require(controller.window)
        window.layoutIfNeeded()
        let timeline = controller.timeline
        var messages: [TimelineRowView] = []
        timeline.table.enumerateAvailableRowViews { view, _ in
            if let row = view as? TimelineRowView, case .message? = row.item?.content {
                messages.append(row)
            }
        }
        let hovered = try #require(messages.dropFirst().first, "a message under another")
        timeline.hoverChanged(hovered, hovering: true)
        window.layoutIfNeeded()
        let bar = timeline.hoverBar.convert(timeline.hoverBar.bounds, to: nil)
        let list = session.list
        var rowMiddles: [CGPoint] = []
        list.table.enumerateAvailableRowViews { view, _ in
            let frame = view.convert(view.bounds, to: nil)
            rowMiddles.append(CGPoint(x: frame.midX, y: frame.midY))
        }

        // Act
        let barHits = [CGPoint(x: bar.midX, y: bar.minY + 6), CGPoint(x: bar.midX, y: bar.maxY - 6)].map { point in
            if case .view(let hit) = timeline.hoverBar.windowHit(at: point) { hit.isDescendant(of: timeline.hoverBar) } else { false }
        }
        let rowHits = rowMiddles.map { point in
            if case .view(let hit) = list.table.windowHit(at: point) { hit.isDescendant(of: list.table) } else { false }
        }
        let flipped = window.contentView?.isFlipped
        _ = await scene.quit(composition, run: run)

        // Assert
        #expect(flipped == true, "the real window's content view is flipped")
        #expect(!timeline.hoverBar.isHidden && barHits == [true, true], "\(barHits)")
        #expect(!rowHits.isEmpty && rowHits.allSatisfy { $0 }, "\(rowHits)")
    }
}
