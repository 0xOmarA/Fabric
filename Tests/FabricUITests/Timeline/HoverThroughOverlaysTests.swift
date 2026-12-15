import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// While something that takes the click lies over the transcript (the Delete modal's scrim, the health line's clear
/// card layer, a jump pill, the next message's hover bar over a replies bar), nothing is hovered under it: the pointer hovers a message only where a click would reach it. Once
/// the overlay goes, the next move of the pointer hovers what is under it. Each test walks a pointer path through the
/// real rows, bar and overlay of a timeline in a window (`PointerPath`).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HoverThroughOverlaysTests {
    /// With the Delete modal open, the pointer crossing the dimmed transcript, the bar's place and the row above hovers
    /// nothing, and the bar the hover had before goes; a press where the bar was reaches the scrim, which cancels the
    /// modal and acts on no message; then the next move hovers the message under the pointer again.
    @Test(arguments: PointerPath.Order.allCases)
    func deleteModalsScrimHoversNoMessageUnderIt(order: PointerPath.Order) async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: .leftToRight)
        let pointer = PointerPath(window: scene.window.window, order: order)
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let before = scene.state()
        let bar = scene.barFrame()
        let preview = try #require(scene.window.timeline.messagePreview(of: try EventId("$m1")))
        var answers: [Bool] = []
        _ = try #require(DeleteMessageModal.show(preview, in: scene.window.window) { answers.append($0) })

        // Act
        var seen: [String] = []
        for (name, point) in [
            ("in the row", CGPoint(x: scene.inLowerRowAwayFromBar.x + 6, y: scene.inLowerRowAwayFromBar.y)),
            ("bar's lower half", CGPoint(x: bar.midX, y: scene.line - 4)), ("bar's upper half", CGPoint(x: bar.midX, y: scene.line + 4)),
            ("row above", CGPoint(x: scene.upperRowFrame().midX, y: scene.upperRowFrame().maxY - 4)),
        ] {
            pointer.move(to: point)
            seen.append("\(name): \(scene.state())")
        }
        let pressed = pointer.press(at: CGPoint(x: bar.midX, y: scene.line + 4))
        let closed = DeleteMessageModal.showing(in: scene.window.window) == nil
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let after = scene.state()
        let performed = scene.window.actions.performed
        await scene.close()

        // Assert
        #expect(before == scene.hoveredLower, "\(before)")
        #expect(seen.allSatisfy { $0.hasSuffix("none hovered") }, "\(seen)")
        #expect(pressed is ModalScrimView, "\(String(describing: pressed))")
        #expect(closed && answers == [false], "\(answers)")
        #expect(performed.isEmpty, "\(performed)")
        #expect(after == scene.hoveredLower, "\(after)")
    }

    /// With a health line's card showing, its clear layer over the window takes every click outside the card: the
    /// pointer crossing the transcript under it hovers nothing; a press there closes the card and acts on no message;
    /// then the next move hovers the message under the pointer.
    @Test func healthCardsClearLayerHoversNoMessageUnderIt() async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: .leftToRight)
        let window = scene.window.window
        let content = try #require(window.contentView)
        let pointer = PointerPath(window: window)
        let card = NSViewController()
        card.view = NSView(frame: NSRect(x: 0, y: 0, width: HealthDetailSurface.width, height: 80))
        var closedCards = 0
        let surface = HealthLinesView.makeDetailSurface(content: card, label: "Details") { _ in closedCards += 1 }
        surface.mount(in: window, over: content, beside: CGRect(x: 0, y: 0, width: 10, height: 10))
        let lower = scene.lowerRowFrame()
        let upper = scene.upperRowFrame()

        // Act
        var seen: [String] = []
        for point in [scene.inLowerRowAwayFromBar, CGPoint(x: lower.maxX - 40, y: scene.line - 4), CGPoint(x: lower.maxX - 40, y: scene.line + 4), CGPoint(x: upper.midX, y: upper.maxY - 4)] {
            pointer.move(to: point)
            seen.append(scene.state())
        }
        let pressed = pointer.press(at: scene.inLowerRowAwayFromBar)
        pointer.move(to: CGPoint(x: scene.inLowerRowAwayFromBar.x + 6, y: scene.inLowerRowAwayFromBar.y))
        let after = scene.state()
        let performed = scene.window.actions.performed
        await scene.close()

        // Assert
        #expect(seen.allSatisfy { $0 == "none hovered" }, "\(seen)")
        #expect(pressed === surface)
        #expect(closedCards == 1 && surface.isClosed)
        #expect(performed.isEmpty, "\(performed)")
        #expect(after == scene.hoveredLower, "\(after)")
    }

    /// A pointer resting on a jump pill (the new-messages pill 8 pt under the list's top, over the rows) hovers no
    /// message: the message under the pill loses its hover and the bar goes as the pointer reaches the pill, a press
    /// there reaches the pill's button and acts on no message, and the message takes the hover back as the pointer leaves
    /// the pill onto it.
    @Test(arguments: PointerPath.Order.allCases)
    func jumpPillHoversNoMessageUnderIt(order: PointerPath.Order) async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: .leftToRight, messages: 40)
        let timeline = scene.window.timeline
        #expect(timeline.jumpPills.isEmpty)
        #expect(timeline.loadedJumpStatus == nil)
        timeline.showJumpPill(adding: 3)
        scene.window.layout()
        let pill = try #require(timeline.jumpPills[.newBelow])
        let pillFrame = pill.convert(pill.bounds, to: nil)
        let pointer = PointerPath(window: scene.window.window, order: order)
        let beside = CGPoint(x: pillFrame.minX - 30, y: pillFrame.midY)
        let under = try #require(scene.rowItem(under: CGPoint(x: pillFrame.midX, y: pillFrame.midY)), "a message lies under the pill")

        // Act
        pointer.move(to: beside)
        let besideHover = timeline.hoveredItem
        pointer.move(to: CGPoint(x: pillFrame.minX + 4, y: pillFrame.midY))
        let onEdge = scene.state()
        pointer.move(to: CGPoint(x: pillFrame.midX, y: pillFrame.midY))
        let onMiddle = scene.state()
        let pressed = pointer.press(at: CGPoint(x: pillFrame.midX, y: pillFrame.midY))
        pointer.move(to: CGPoint(x: pillFrame.midX, y: pillFrame.minY - 2))
        let below = (hovered: timeline.hoveredItem, under: scene.rowItem(under: CGPoint(x: pillFrame.midX, y: pillFrame.minY - 2))?.id)
        let performed = scene.window.actions.performed
        await scene.close()

        // Assert
        #expect(besideHover == under.id, "the message beside the pill is hovered first")
        #expect(onEdge == "none hovered" && onMiddle == "none hovered", "\(onEdge); \(onMiddle)")
        #expect(pressed.map { $0.isDescendant(of: pill) } == true, "\(String(describing: pressed))")
        #expect(performed.isEmpty, "\(performed)")
        #expect(below.hovered != nil && below.hovered == below.under, "\(below)")
    }

    /// A thread root's replies bar lies at the root's bottom, and the next message's hover bar rises over its lower part.
    /// With the pointer inside that hover bar over the replies bar, the replies bar shows no hover (the hover bar takes
    /// the click there); once the pointer leaves the hover bar sideways onto the uncovered part of the replies bar, the
    /// replies bar shows its hover, and the root takes the message hover.
    @Test(arguments: PointerPath.Order.allCases)
    func repliesBarUnderTheNextMessagesBarShowsNoHover(order: PointerPath.Order) async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: .leftToRight, threadOn: 0)
        let root = try #require(scene.row(scene.upper))
        let replies = root.repliesBar
        let pointer = PointerPath(window: scene.window.window, order: order)
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let bar = scene.barFrame()
        let repliesFrame = replies.convert(replies.bounds, to: nil)
        let covered = bar.intersection(repliesFrame)
        try #require(!replies.isHidden && !covered.isEmpty && repliesFrame.minX < bar.minX - 12, "the hover bar covers part of the replies bar: \(bar), \(repliesFrame)")

        // Act
        pointer.move(to: CGPoint(x: bar.minX + 4, y: bar.minY + 2))
        pointer.move(to: CGPoint(x: covered.midX, y: covered.midY))
        let underBar = (hovered: replies.hovered, state: scene.state())
        pointer.move(to: CGPoint(x: bar.minX - 8, y: covered.midY))
        let beside = (hovered: replies.hovered, state: scene.state())
        await scene.close()

        // Assert
        #expect(!underBar.hovered && underBar.state == scene.hoveredLower, "\(underBar)")
        #expect(beside.hovered && beside.state == scene.hoveredUpper, "\(beside)")
    }

    /// The pointer rests on a thread root's replies bar, which shows its hover; a scroll then moves the bar from under
    /// the pointer without the pointer moving: the replies bar drops its hover at once, before the pointer next moves,
    /// and stays without it after.
    @Test func repliesBarDropsItsHoverWhenAScrollMovesItFromUnderAStillPointer() async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: .leftToRight, messages: 40, threadOn: 36)
        let root = try #require(scene.window.rowViews().values.first { $0.item?.id == .item(.event(try EventId("$m36"))) }, "the root shows")
        let replies = root.repliesBar
        let frame = replies.convert(replies.bounds, to: nil)
        let resting = CGPoint(x: frame.minX + 20, y: frame.midY)
        let pointer = PointerPath(window: scene.window.window)
        pointer.move(through: [CGPoint(x: frame.minX + 20, y: frame.minY - 2), resting])
        scene.window.timeline.pointerSource = { resting }
        let before = replies.hovered

        // Act
        scene.scroll(by: 160)
        let afterScroll = (hovered: replies.hovered, frame: replies.convert(replies.bounds, to: nil))
        pointer.settle()
        let afterMove = replies.hovered
        await scene.close()

        // Assert
        #expect(!replies.isHidden && before, "the replies bar under the pointer shows its hover")
        #expect(!afterScroll.frame.contains(resting), "the scroll moved the replies bar away: \(afterScroll.frame)")
        #expect(!afterScroll.hovered, "no hover once the scroll moved it away")
        #expect(!afterMove, "none after the pointer's next move")
    }
}
