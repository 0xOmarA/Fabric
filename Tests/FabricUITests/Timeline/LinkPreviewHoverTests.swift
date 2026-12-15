import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// A link preview card shows its hover (the Hide Preview symbol) and the pointing hand only where a click would reach it
/// (`receivesClick(at:)`), both from the same answer:
/// not under a view lying over the transcript, not under the next message's hover bar, not under a jump pill; the next
/// move of the pointer onto an uncovered part shows it again. Each test walks a pointer path through the real rows,
/// cards, hover bar and pill of a timeline in a window (`PointerPath`), in both orders of exit and enter events.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LinkPreviewHoverTests {
    /// The card of the second of three messages: hovered when the pointer is over it; not under a view laid over the
    /// window, and hovered again once that view goes; not where the third message's hover bar lies over it (the window
    /// is narrowed so the bar reaches the card), and hovered again beside the bar.
    @Test(arguments: PointerPath.Order.allCases)
    func cardIsHoveredOnlyWhereAClickWouldReachIt(order: PointerPath.Order) async throws {
        // Arrange
        let scene = try await PreviewScene.make(LinkPreviewTimelineTests.messages(3, links: [1]))
        await scene.previews.untilSettled()
        scene.window.window.setContentSize(NSSize(width: 600, height: TimelineWindow.size.height))
        await scene.window.run { scene.window.scheduler.state == .paused }
        scene.window.layout()
        let card = try #require(Self.card(of: "$m1", in: scene))
        card.pointerCursor.show = { _ in }
        let lower = try #require(Self.rowFrame(of: "$m2", in: scene))
        let pointer = PointerPath(window: scene.window.window, order: order)
        let content = try #require(scene.window.window.contentView)

        // Act
        let cardFrame = card.convert(card.bounds, to: nil)
        pointer.move(to: CGPoint(x: cardFrame.minX + 20, y: cardFrame.midY))
        let uncovered = (card.hovering, card.hideButton.image != nil)
        let handUncovered = card.pointerCursor.shown
        let overlay = NSView(frame: content.bounds)
        content.addSubview(overlay)
        pointer.move(to: CGPoint(x: cardFrame.minX + 24, y: cardFrame.midY))
        let underOverlay = card.hovering
        overlay.removeFromSuperview()
        pointer.move(to: CGPoint(x: cardFrame.minX + 20, y: cardFrame.midY))
        let overlayGone = card.hovering
        pointer.move(to: CGPoint(x: lower.midX, y: lower.minY + 4))
        let bar = scene.window.timeline.hoverBar.convert(scene.window.timeline.hoverBar.bounds, to: nil)
        let covered = bar.intersection(cardFrame)
        try #require(!covered.isEmpty && cardFrame.minX < bar.minX - 12, "the next message's bar lies over the card: \(bar), \(cardFrame)")
        pointer.move(to: CGPoint(x: bar.minX + 4, y: bar.minY + 2))
        pointer.move(to: CGPoint(x: covered.midX, y: covered.midY))
        let underBar = (card.hovering, card.hideButton.image != nil)
        let handUnderBar = card.pointerCursor.shown
        pointer.move(to: CGPoint(x: bar.minX - 8, y: covered.midY))
        let besideBar = card.hovering
        scene.close()

        // Assert
        #expect(uncovered == (true, true))
        #expect(handUncovered == .pointingHand)
        #expect(handUnderBar == .arrow)
        #expect(!underOverlay)
        #expect(overlayGone)
        #expect(underBar == (false, false))
        #expect(besideBar)
    }

    /// A card lying under the new-messages pill: hovered beside the pill, not where the pill lies over it, and hovered
    /// again as the pointer leaves the pill onto the card below it.
    @Test(arguments: PointerPath.Order.allCases)
    func cardUnderAJumpPillIsNotHoveredThere(order: PointerPath.Order) async throws {
        // Arrange
        let scene = try await PreviewScene.make(LinkPreviewTimelineTests.messages(40, links: Set(0..<40)))
        await scene.previews.untilSettled()
        let timeline = scene.window.timeline
        timeline.showJumpPill(adding: 3)
        scene.window.layout()
        let pill = try #require(timeline.jumpPills[.newBelow])
        let pillFrame = pill.convert(pill.bounds, to: nil)
        let first = try #require(Self.visibleCards(in: scene).first)
        let firstFrame = first.convert(first.bounds, to: nil)
        let clip = timeline.scrollView.contentView
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: clip.bounds.minY + (pillFrame.midY - firstFrame.midY)))
        timeline.scrollView.reflectScrolledClipView(clip)
        scene.window.layout()
        await scene.previews.untilSettled()
        scene.window.layout()
        let card = try #require(
            Self.visibleCards(in: scene).first { $0.convert($0.bounds, to: nil).contains(CGPoint(x: pillFrame.midX, y: pillFrame.midY)) },
            "a card lies under the pill")
        card.pointerCursor.show = { _ in }
        let cardFrame = card.convert(card.bounds, to: nil)
        let pointer = PointerPath(window: scene.window.window, order: order)

        // Act
        pointer.move(to: CGPoint(x: max(pillFrame.minX - 30, cardFrame.minX + 4), y: pillFrame.midY))
        let beside = card.hovering
        pointer.move(to: CGPoint(x: pillFrame.minX + 4, y: pillFrame.midY))
        let onEdge = card.hovering
        pointer.move(to: CGPoint(x: pillFrame.midX, y: pillFrame.midY))
        let onMiddle = card.hovering
        let handOnMiddle = card.pointerCursor.shown
        pointer.move(to: CGPoint(x: pillFrame.midX, y: max(pillFrame.minY - 2, cardFrame.minY + 2)))
        let below = card.hovering
        scene.close()

        // Assert
        #expect(beside)
        #expect(!onEdge && !onMiddle)
        #expect(handOnMiddle != .pointingHand)
        #expect(below)
    }

    /// The shown card of the row of `event`.
    static func card(of event: String, in scene: PreviewScene) -> LinkPreviewCardView? {
        let id = TimelineRowID.item(.event(try! EventId(event)))
        return scene.window.rowViews().values.first { $0.item?.id == id }?.previewCards.first { !$0.isHidden }
    }

    /// The window frame of the row of `event`.
    static func rowFrame(of event: String, in scene: PreviewScene) -> CGRect? {
        let id = TimelineRowID.item(.event(try! EventId(event)))
        return scene.window.rowViews().values.first { $0.item?.id == id }.map { $0.convert($0.bounds, to: nil) }
    }

    /// The shown cards of the loaded rows, top first.
    static func visibleCards(in scene: PreviewScene) -> [LinkPreviewCardView] {
        scene.window.rowViews().sorted { $0.key < $1.key }.flatMap { $0.value.previewCards.filter { !$0.isHidden } }
    }
}
