import AppKit
import FabricAppRole
import FabricCore
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The resizable panes of the main window keep their limits on the paths AppKit takes (DESIGN.md 3.3.3): a divider drag
/// goes through the split view's delegate (`constrainSplitPosition`) and then the items' own limits as the split view
/// sets the position; a window resize goes through the items' constraints. The list pane is never narrower than 200 pt
/// in either view (Slack's sidebar stops shrinking), the right card (a thread or a profile) stays within 320 to 520 pt
/// and the conversation card keeps 400 pt. As the window narrows the right card takes the conversation card's place
/// first, then the list pane collapses, and widening brings them back in the other order; the window's own minimum is the rail
/// and the conversation card at its minimum, narrow enough to share a 14-inch screen side by side (756 pt).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ShellPaneLimitsTests {
    /// Drags of the list pane's divider ending at 199, 150, 120 and 60 pt leave the pane at 200 pt, in the Home list and in
    /// the DMs view; one ending at 230 pt leaves it there.
    @Test(arguments: [ListPaneWidthKind.home, .directMessages])
    func listPaneCannotBeDraggedNarrowerThanItsMinimum(view: ListPaneWidthKind) throws {
        // Arrange
        let (scene, controller, window) = try Self.window(width: 1440)
        defer { withExtendedLifetime(scene) {} }
        let split = controller.split
        split.showListView(view)
        window.layoutIfNeeded()

        // Act
        let widths = [199, 150, 120, 60, 230].map { (proposed: CGFloat) -> CGFloat in
            Self.drag(divider: 0, to: proposed, in: split, window: window)
            return split.listItem.viewController.view.frame.width
        }

        // Assert
        #expect(widths == [200, 200, 200, 200, 230])
        #expect(split.listItem.isCollapsed == false)
    }

    /// Narrowing the window from 1440 pt to its minimum, 10 pt at a time, and widening it back, with the list pane shown
    /// in either view and with the right card open, never leaves the list pane shown narrower than 200 pt, the
    /// conversation card narrower than 400 pt or the right card outside 320 to 520 pt; the right card never closes: it
    /// takes the conversation card's place before the list pane collapses, and is back beside it at 1440 pt.
    @Test(arguments: [(ListPaneWidthKind.home, false), (.home, true), (.directMessages, false), (.directMessages, true)])
    func windowResizeNeverSqueezesAPane(view: ListPaneWidthKind, rightCard: Bool) throws {
        // Arrange
        let (scene, controller, window) = try Self.window(width: 1440)
        defer { withExtendedLifetime(scene) {} }
        let split = controller.split
        split.showListView(view)
        if rightCard {
            split.showRightCard(true)
        }
        window.layoutIfNeeded()
        let narrowest = window.contentMinSize.width

        // Act
        var faults: [String] = []
        let widths = Array(stride(from: 1440, through: narrowest, by: -10)) + Array(stride(from: narrowest, through: 1440, by: 10))
        for width in widths {
            window.setContentSize(NSSize(width: width, height: 800))
            window.layoutIfNeeded()
            faults += Self.faults(of: controller, at: width)
            if split.listCollapse == .narrowWindow, !split.rightCardItem.isCollapsed, !split.rightCardStacked {
                faults.append("\(Int(width)): the list pane collapsed while the right card stayed beside the conversation")
            }
            if rightCard, split.rightCardItem.isCollapsed {
                faults.append("\(Int(width)): the right card closed")
            }
        }
        let back = (list: !split.listItem.isCollapsed, right: !split.rightCardItem.isCollapsed)

        // Assert
        #expect(faults == [])
        #expect(back.list)
        #expect(back.right == rightCard)
    }

    /// Drags of the right card's divider that would make the card 250 or 600 pt wide leave it at 320 and 520 pt, for a
    /// thread and a profile alike (the card is one item).
    @Test func rightCardStaysWithinItsRange() throws {
        // Arrange
        let (scene, controller, window) = try Self.window(width: 1440)
        defer { withExtendedLifetime(scene) {} }
        let split = controller.split
        split.showRightCard(true)
        window.layoutIfNeeded()
        let divider = split.splitViewItems.count - 2
        let right = { controller.shell.rightCard.card.frame.width }

        // Act
        Self.drag(divider: divider, to: split.splitView.bounds.width - 250, in: split, window: window)
        let narrowed = right()
        Self.drag(divider: divider, to: split.splitView.bounds.width - 600, in: split, window: window)
        let widened = right()

        // Assert
        #expect(narrowed == 320)
        #expect(widened == 520)
        #expect(split.conversationItem.viewController.view.frame.width >= 400)
    }

    /// The window's minimum content width is the rail, which holds the spaces, and the conversation card at its 400 pt, which
    /// leaves Fabric room to share a 14-inch MacBook's screen side by side with another app (756 pt).
    @Test func windowMinimumIsTheRailAndTheConversation() throws {
        // Arrange
        let (scene, _, window) = try Self.window(width: 1440)
        defer { withExtendedLifetime(scene) {} }

        // Act
        let minimum = window.contentMinSize.width

        // Assert
        #expect(minimum == FabricMetric[.railWidth] + MainSplitViewController.contentMinimum)
        #expect(minimum <= 756)
    }

    /// A divider drag as AppKit makes one: the split view's delegate constrains the proposed position, then the split
    /// view sets it, which applies the items' own limits, and the window lays out.
    static func drag(divider: Int, to proposed: CGFloat, in split: MainSplitViewController, window: NSWindow) {
        let splitView = split.splitView
        var position = proposed
        if let delegate = splitView.delegate {
            position = delegate.splitView?(splitView, constrainMinCoordinate: position, ofSubviewAt: divider) ?? position
            position = delegate.splitView?(splitView, constrainMaxCoordinate: position, ofSubviewAt: divider) ?? position
            position = delegate.splitView?(splitView, constrainSplitPosition: position, ofSubviewAt: divider) ?? position
        }
        splitView.setPosition(position, ofDividerAt: divider)
        window.layoutIfNeeded()
    }

    /// What breaks a limit in `controller`'s split at window width `width`; the right card is measured by its card, which
    /// its item holds with the trailing gutter after it.
    static func faults(of controller: MainWindowController, at width: CGFloat) -> [String] {
        let split = controller.split
        var faults: [String] = []
        let list = split.listItem.viewController.view.frame.width
        if !split.listItem.isCollapsed, list < 200 - 0.5 {
            faults.append("\(Int(width)): the list pane is \(list) wide")
        }
        let conversation = split.conversationItem.viewController.view.frame.width
        if !split.conversationItem.isCollapsed, conversation < 400 - 0.5 {
            faults.append("\(Int(width)): the conversation card is \(conversation) wide")
        }
        let right = controller.shell.rightCard.card.frame.width
        if !split.rightCardItem.isCollapsed, split.rightCardStacked, !split.conversationItem.isCollapsed || right < 400 - 0.5 {
            faults.append("\(Int(width)): the stacked right card is \(right) wide")
        }
        if !split.rightCardItem.isCollapsed, !split.rightCardStacked, right < 320 - 0.5 || right > 520 + 0.5 {
            faults.append("\(Int(width)): the right card is \(right) wide")
        }
        return faults
    }

    /// The production window of a scene, `width` wide and 900 tall.
    static func window(width: CGFloat) throws -> (AppScene, MainWindowController, NSWindow) {
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        let window = try #require(controller.window)
        controller.present()
        window.setContentSize(NSSize(width: width, height: 900))
        window.layoutIfNeeded()
        return (scene, controller, window)
    }
}
