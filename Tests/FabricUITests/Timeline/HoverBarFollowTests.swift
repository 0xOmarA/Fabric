import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// The hover bar follows its message without a pointer move: when the bar moves under a still pointer, its cells' hover
/// fill follows where the pointer is; when the bar's message changes under it (a reaction arrives), the bar shows what
/// the message now holds. Each test walks the pointer through the real rows and bar (`PointerPath`).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HoverBarFollowTests {
    /// The pointer rests on the bar's Reply cell, which draws its hover fill; the bar then moves to another message
    /// without the pointer moving (as when ↑ selects the message above from the keyboard): the Reply cell, now away from
    /// the pointer, draws no fill.
    @Test func cellFillFollowsThePointerWhenTheBarMovesUnderIt() async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: .leftToRight)
        let timeline = scene.window.timeline
        let pointer = PointerPath(window: scene.window.window)
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let replyFrame = try scene.cellFrame(.reply)
        let onReply = CGPoint(x: replyFrame.midX, y: replyFrame.minY + 4)
        pointer.move(through: [CGPoint(x: replyFrame.midX, y: replyFrame.minY - 2), onReply])
        let reply = try #require(timeline.hoverBar.cellButtons.compactMap { $0 as? HoverCellButton }.first { $0.barCell == .reply })
        let filledBefore = reply.hovering
        let upperRow = try #require(scene.row(scene.upper))

        // Act
        timeline.hoverChanged(upperRow, hovering: true)
        scene.window.layout()
        let moved = (bar: timeline.hoveredItem, frame: reply.convert(reply.bounds, to: nil), filled: reply.hovering)
        await scene.close()

        // Assert
        #expect(filledBefore, "the cell under the pointer draws its fill")
        #expect(moved.bar == scene.upper.id && !moved.frame.contains(onReply), "the bar moved off the pointer: \(moved.frame)")
        #expect(!moved.filled, "the Reply cell away from the pointer draws no fill")
    }

    /// The pointer hovers a message the account has not reacted to; the account's 👀 on it then arrives (from this or
    /// another of the account's devices): the bar over it draws 👀 pressed and the message keeps its hover, with no
    /// pointer move.
    @Test func reactionArrivingForTheHoveredMessageDrawsPressed() async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: .leftToRight)
        let window = scene.window
        let pointer = PointerPath(window: window.window)
        let upper = scene.upperRowFrame()
        pointer.move(to: CGPoint(x: upper.midX, y: upper.maxY - 4))
        let before = (state: scene.state(), pressed: scene.pressedEmoji())

        // Act
        try await window.store.sync([
            ListsMessage(
                "$own", in: try RoomId("!reach:example.org"), from: ListsStore.me, type: "m.reaction",
                content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$m0","key":"👀"}}"#, at: 1_699_951_000_000)
        ])
        await window.run {
            let item = window.timeline.displayed.first { $0.id == scene.upper.id }
            return item.map { TimelineRowHeader.header(of: $0.content)?.reactions.isEmpty == false } == true
        }
        let after = (state: scene.state(), pressed: scene.pressedEmoji())
        await scene.close()

        // Assert
        #expect(before.state == scene.hoveredUpper && before.pressed.isEmpty, "\(before)")
        #expect(after.state == scene.hoveredUpper, "\(after.state)")
        #expect(after.pressed == ["👀"], "\(after.pressed)")
    }
}
