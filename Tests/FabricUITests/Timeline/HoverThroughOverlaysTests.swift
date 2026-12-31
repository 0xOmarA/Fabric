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
        let scene = try await HoverScene.make(direction: .leftToRight)
        let pointer = PointerPath(window: scene.window.window, order: order)
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let before = scene.state()
        let bar = scene.barFrame()
        let preview = try #require(scene.window.timeline.messagePreview(of: try EventId("$m1")))
        var answers: [Bool] = []
        _ = try #require(DeleteMessageModal.show(preview, in: scene.window.window) { answers.append($0) })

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

        #expect(besideHover == under.id, "the message beside the pill is hovered first")
        #expect(onEdge == "none hovered" && onMiddle == "none hovered", "\(onEdge); \(onMiddle)")
        #expect(pressed.map { $0.isDescendant(of: pill) } == true, "\(String(describing: pressed))")
        #expect(performed.isEmpty, "\(performed)")
        #expect(below.hovered != nil && below.hovered == below.under, "\(below)")
    }

    /// Crossing from a message's actions to the lower edge of the preceding replies must
    /// switch the target, even in the horizontal span shared by the two controls.
    @Test(arguments: PointerPath.Order.allCases)
    func theWholeRepliesButtonIsReachableBesideTheNextMessagesBar(order: PointerPath.Order) async throws {
        let scene = try await HoverScene.make(direction: .leftToRight, threadOn: 0)
        let root = try #require(scene.row(scene.upper))
        let replies = root.repliesBar
        let pointer = PointerPath(window: scene.window.window, order: order)
        pointer.move(to: scene.inLowerRowAwayFromBar)
        let bar = scene.barFrame()
        let repliesFrame = replies.convert(replies.bounds, to: nil)
        let crossing = bar.minX + 16
        try #require(!replies.isHidden && crossing < repliesFrame.maxX && crossing > repliesFrame.minX)
        #expect(!bar.intersects(repliesFrame))

        pointer.move(to: CGPoint(x: crossing, y: bar.midY))
        let underBar = (hovered: replies.hovered, state: scene.state())
        let destination = CGPoint(x: crossing, y: repliesFrame.minY + 3)
        pointer.move(to: destination)
        let timeline = scene.window.timeline
        #expect(replies.hovered && root.hovering && timeline.hoverBar.isHidden)
        #expect(timeline.actionUnderPointer(at: destination) == scene.upper.id)
        for sender in [root.senderNameTarget, root.senderPictureTarget] {
            let point = sender.convert(CGPoint(x: sender.bounds.midX, y: sender.bounds.midY), to: nil)
            pointer.move(to: point)
            #expect(!sender.isHidden && root.hovering && timeline.hoverBar.isHidden)
            #expect(scene.window.window.contentView?.hitTest(point) === sender)
        }
        let frame = scene.upperRowFrame()
        pointer.move(to: CGPoint(x: frame.midX, y: frame.maxY - 28))
        let backOnMessage = scene.state()
        await scene.close()

        #expect(!underBar.hovered && underBar.state == scene.hoveredLower, "\(underBar)")
        #expect(backOnMessage == scene.hoveredUpper)
    }

    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func theReactionKeepsItsTargetWithoutShowingTheSameActionsTwice(direction: LayoutDirection) async throws {
        let scene = try await HoverScene.make(direction: direction, ownReaction: "👀")
        let root = try #require(scene.row(scene.upper))
        let timeline = scene.window.timeline
        let pointer = PointerPath(window: scene.window.window)
        for button in root.pills.buttons {
            let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
            pointer.move(to: point)
            #expect(root.hovering && timeline.hoverBar.isHidden)
            #expect(timeline.actionUnderPointer(at: point) == scene.upper.id)
        }
        pointer.move(to: scene.inLowerRowAwayFromBar)
        #expect(scene.state() == scene.hoveredLower)
        await scene.close()
    }

    /// When the list catches up with incoming messages, a thread can move
    /// under a stationary pointer without AppKit delivering an entry or exit.
    @Test func leavingAThreadThatMovedUnderThePointerClearsItsHighlight() async throws {
        let scene = try await HoverScene.make(direction: .leftToRight, threadOn: 0)
        let link = try #require(scene.row(scene.upper)?.repliesBar)
        let next = try #require(scene.row(scene.lower))
        let resting = link.convert(CGPoint(x: 46, y: link.bounds.midY), to: nil)
        let timeline = scene.window.timeline
        timeline.pointerSource = { resting }
        timeline.viewportChanged()
        #expect(link.hovered)
        timeline.pointerMoved(in: next, to: scene.inLowerRowAwayFromBar)
        #expect(!link.hovered && timeline.hoveredItem == scene.lower.id)
        await scene.close()
    }

    /// The pointer rests on a thread root's replies bar, which shows its hover; a scroll then moves the bar from under
    /// the pointer without the pointer moving: the replies bar drops its hover at once, before the pointer next moves,
    /// and stays without it after.
    @Test func repliesBarDropsItsHoverWhenAScrollMovesItFromUnderAStillPointer() async throws {
        let scene = try await HoverScene.make(direction: .leftToRight, messages: 40, threadOn: 36)
        let root = try #require(scene.window.rowViews().values.first { $0.item?.id == .item(.event(try EventId("$m36"))) }, "the root shows")
        let replies = root.repliesBar
        let frame = replies.convert(replies.bounds, to: nil)
        let resting = CGPoint(x: frame.minX + 20, y: frame.midY)
        let pointer = PointerPath(window: scene.window.window)
        pointer.move(through: [CGPoint(x: frame.minX + 20, y: frame.minY - 2), resting])
        scene.window.timeline.pointerSource = { resting }
        let before = replies.hovered

        scene.scroll(by: 160)
        let afterScroll = (hovered: replies.hovered, frame: replies.convert(replies.bounds, to: nil))
        pointer.settle()
        let afterMove = replies.hovered
        await scene.close()

        #expect(!replies.isHidden && before, "the replies bar under the pointer shows its hover")
        #expect(!afterScroll.frame.contains(resting), "the scroll moved the replies bar away: \(afterScroll.frame)")
        #expect(!afterScroll.hovered, "no hover once the scroll moved it away")
        #expect(!afterMove, "none after the pointer's next move")
    }
}
