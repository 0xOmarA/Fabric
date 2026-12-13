import AppKit
import FabricComponents
import Foundation
import Testing

@testable import FabricUI

/// Slack's tooltips across the app (`Tooltips`): resting on a control that has a tooltip shows the app's card after
/// the tooltip delay; once one shows, the next control's shows at once; leaving the controls hides it, and a view that
/// shows its own card keeps the tooltips out.
///
/// Each test drives a window that is never ordered in through `pointer(at:in:)` with the window point at a control's
/// middle; the delay is the injected `schedule`, so no test waits on a clock.
@MainActor
@Suite(.serialized)
struct TooltipsTests {
    final class Strip: NSView, TooltipStrip {}

    /// A window with two controls that have tooltips, a plain view and a view that shows its own card.
    @MainActor
    final class Scene {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        let named = NSButton(frame: NSRect(x: 20, y: 20, width: 40, height: 30))
        let texted = NSButton(frame: NSRect(x: 80, y: 20, width: 40, height: 30))
        let plain = NSView(frame: NSRect(x: 140, y: 20, width: 40, height: 30))
        let owning = OwningView(frame: NSRect(x: 200, y: 20, width: 40, height: 30))
        let tooltips = Tooltips()
        /// The delays asked for, with what runs once each has passed.
        var waits: [(TimeInterval, @MainActor () -> Void)] = []

        init() {
            window.isReleasedWhenClosed = false
            let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
            window.contentView = content
            for view in [named, texted, plain, owning] as [NSView] { content.addSubview(view) }
            named.slackTooltip = SlackTooltip("Back in history", keys: ["⌘", "["])
            texted.toolTip = "Members\nIncludes you"
            owning.addSubview(NSButton(frame: NSRect(x: 0, y: 0, width: 40, height: 30)))
            owning.subviews.first?.toolTip = "Hidden"
            tooltips.schedule = { [unowned self] delay, action in self.waits.append((delay, action)) }
        }

        /// The pointer rests at the middle of `view`.
        func rest(on view: NSView) {
            tooltips.pointer(at: view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil), in: window)
        }

        /// A mouse event of `type` at the middle of `view`.
        func mouse(_ type: NSEvent.EventType, on view: NSView) -> NSEvent {
            let point = view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            return NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 1)!
        }

        /// Every delay asked for so far passes.
        func passDelays() {
            let due = waits
            waits = []
            for (_, action) in due { action() }
        }

        func close() {
            tooltips.dismiss()
            HoverCard.shared.withdrawAll()
            window.close()
        }
    }

    /// A view that shows its own card.
    @MainActor
    final class OwningView: NSView, OwnsHoverCard {}

    /// Resting on a control waits for Slack's delay, then shows its name and keys on the card under it.
    @Test func restingShowsTheCardOnlyAfterTheDelay() {
        // Arrange
        let scene = Scene()
        defer { scene.close() }

        // Act
        scene.rest(on: scene.named)
        let shownEarly = HoverCard.shared.isShown
        let delays = scene.waits.map(\.0)
        scene.passDelays()

        // Assert
        #expect(!shownEarly, "the card showed before the delay")
        #expect(delays == [MotionToken.tooltipDelay.seconds])
        #expect(HoverCard.shared.isShown)
        #expect(HoverCard.shared.owner === scene.named)
        #expect(HoverCard.shared.content == .control(title: "Back in history", subtitle: nil, keys: ["⌘", "["], dot: nil))
        #expect(HoverCard.shared.placement == .below)
    }

    /// Once a card shows, the next control's card shows at once, with no second delay; its two-line text reads as a name
    /// and a quieter line.
    @Test func aShownCardMovesStraightToTheNextControl() {
        // Arrange
        let scene = Scene()
        defer { scene.close() }
        scene.rest(on: scene.named)
        scene.passDelays()

        // Act
        scene.rest(on: scene.texted)

        // Assert
        #expect(scene.waits.isEmpty, "the move waited for a second delay")
        #expect(HoverCard.shared.isShown)
        #expect(HoverCard.shared.owner === scene.texted)
        #expect(HoverCard.shared.content == .control(title: "Members", subtitle: "Includes you", keys: [], dot: nil))
    }

    @Test func aFormattingStripKeepsTheFirstPauseThenBridgesTheGaps() throws {
        // Arrange
        let scene = Scene()
        defer { scene.close() }
        let row = Strip(frame: CGRect(x: 0, y: 0, width: 120, height: 60))
        scene.window.contentView?.addSubview(row)
        row.addSubview(scene.named)
        row.addSubview(scene.texted)
        scene.named.slackTooltip = SlackTooltip("Bold", delay: 0.5)
        scene.texted.slackTooltip = SlackTooltip("Italic", delay: 0.5)

        // Act
        scene.rest(on: scene.named)

        // Assert
        #expect(scene.waits.first?.0 == 0.5)
        scene.passDelays()
        scene.tooltips.pointer(at: CGPoint(x: 70, y: 30), in: scene.window)
        #expect(HoverCard.shared.isShown)
        scene.rest(on: scene.texted)
        scene.rest(on: scene.texted)
        #expect(scene.waits.count == 2)
        #expect(try #require(scene.waits.last?.0) < 0.1)
        #expect(HoverCard.shared.owner === scene.named)
        scene.passDelays()
        #expect(HoverCard.shared.isShown)
        #expect(HoverCard.shared.owner === scene.texted)
        #expect(HoverCard.shared.content == .tip("Italic"))
        scene.tooltips.pointer(at: CGPoint(x: 65, y: 30), in: scene.window)
        scene.passDelays()
        #expect(!HoverCard.shared.isShown)
    }

    @Test func sweepingBackOrLeavingTheStripCancelsThePendingLabel() {
        // Arrange
        let scene = Scene()
        defer { scene.close() }
        let row = Strip(frame: CGRect(x: 0, y: 0, width: 120, height: 60))
        scene.window.contentView?.addSubview(row)
        row.addSubview(scene.named)
        row.addSubview(scene.texted)

        // Act
        scene.rest(on: scene.named)
        scene.passDelays()
        scene.rest(on: scene.texted)
        scene.rest(on: scene.named)
        scene.passDelays()

        // Assert
        #expect(HoverCard.shared.owner === scene.named)
        scene.rest(on: scene.texted)
        scene.rest(on: scene.plain)
        #expect(!HoverCard.shared.isShown)
        scene.passDelays()
        #expect(HoverCard.shared.owner == nil)
    }

    /// Leaving the controls for a view with no tooltip hides the card, and a delay that ends later shows nothing.
    @Test func leavingHidesTheCardAndDropsAWaitingShow() {
        // Arrange
        let scene = Scene()
        defer { scene.close() }
        scene.rest(on: scene.named)
        scene.passDelays()
        scene.rest(on: scene.texted)
        scene.rest(on: scene.plain)
        let hiddenAfterLeaving = !HoverCard.shared.isShown

        // Act
        scene.tooltips.dismiss()
        scene.rest(on: scene.named)
        scene.rest(on: scene.plain)
        scene.passDelays()

        // Assert
        #expect(hiddenAfterLeaving)
        #expect(!HoverCard.shared.isShown, "a delay that ended after the pointer left showed a card")
        #expect(scene.tooltips.target == nil)
    }

    /// Holding the control keeps its card up, as Slack's does, and letting go hides it.
    @Test func aHeldControlKeepsItsCardUntilLetGo() {
        // Arrange
        let scene = Scene()
        defer { scene.close() }
        scene.rest(on: scene.named)
        scene.passDelays()

        // Act
        scene.tooltips.handle(scene.mouse(.leftMouseDown, on: scene.named))
        let shownWhileHeld = HoverCard.shared.isShown
        scene.tooltips.handle(scene.mouse(.leftMouseUp, on: scene.named))

        // Assert
        #expect(shownWhileHeld, "the card hid as the control was pressed")
        #expect(!HoverCard.shared.isShown, "the card stayed after the control was let go")
    }

    /// Pulling a held button out of reach cancels its hint, including a hint still waiting to appear.
    @Test(arguments: [false, true]) func draggingOutsideCancelsTheHeldTip(shown: Bool) {
        // Arrange
        let scene = Scene()
        defer { scene.close() }
        scene.rest(on: scene.named)
        if shown { scene.passDelays() }

        // Act
        scene.tooltips.handle(scene.mouse(.leftMouseDown, on: scene.named))
        scene.tooltips.handle(scene.mouse(.leftMouseDragged, on: scene.named))
        let stillHeld = scene.tooltips.target === scene.named
        scene.tooltips.handle(scene.mouse(.leftMouseDragged, on: scene.plain))
        scene.passDelays()

        // Assert
        #expect(stillHeld)
        #expect(scene.tooltips.target == nil)
        #expect(!HoverCard.shared.isShown)
    }

    @Test func aHiddenOrDetachedControlDropsItsTipWithoutAMouseMove() {
        let scene = Scene()
        defer { scene.close() }
        scene.rest(on: scene.named)
        scene.passDelays()
        #expect(HoverCard.shared.isShown)

        scene.named.isHidden = true
        NotificationCenter.default.post(name: NSWindow.didUpdateNotification, object: scene.window)
        #expect(!HoverCard.shared.isShown)
        #expect(scene.tooltips.target == nil)

        scene.rest(on: scene.texted)
        scene.texted.removeFromSuperview()
        NotificationCenter.default.post(name: NSWindow.didUpdateNotification, object: scene.window)
        scene.passDelays()
        #expect(!HoverCard.shared.isShown)
        #expect(scene.tooltips.target == nil)
    }

    @Test func aWindowUpdateKeepsAStationaryTipUntilItsTargetMovesAway() {
        let scene = Scene()
        defer { scene.close() }
        scene.rest(on: scene.named)
        scene.passDelays()
        NotificationCenter.default.post(name: NSWindow.didUpdateNotification, object: scene.window)
        #expect(HoverCard.shared.isShown)

        scene.named.setFrameOrigin(CGPoint(x: 70, y: 100))
        NotificationCenter.default.post(name: NSWindow.didUpdateNotification, object: scene.window)
        #expect(!HoverCard.shared.isShown)
        #expect(scene.tooltips.target == nil)
    }

    /// A press anywhere else hides the card at once.
    @Test func aPressElsewhereHidesTheCard() {
        // Arrange
        let scene = Scene()
        defer { scene.close() }
        scene.rest(on: scene.named)
        scene.passDelays()

        // Act
        scene.tooltips.handle(scene.mouse(.leftMouseDown, on: scene.plain))

        // Assert
        #expect(!HoverCard.shared.isShown)
    }

    /// A control inside a view that shows its own card gets no tooltip.
    @Test func aViewWithItsOwnCardKeepsTheTooltipsOut() {
        // Arrange
        let scene = Scene()
        defer { scene.close() }

        // Act
        scene.rest(on: scene.owning)
        scene.passDelays()

        // Assert
        #expect(!HoverCard.shared.isShown)
        #expect(scene.tooltips.target == nil)
    }
}
