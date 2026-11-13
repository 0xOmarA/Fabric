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
/// in either view (Slack's sidebar stops shrinking; a pane that cannot fit collapses instead), the right card (a thread
/// or a profile) stays within 320 to 520 pt, the conversation card keeps 400 pt, and the window's own minimum holds the
/// rail, the list pane, the conversation card and the right card at their minimums.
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

    /// Narrowing the window from 1440 pt to its minimum, 10 pt at a time, with the list pane shown in either view and with
    /// the right card open, never leaves the list pane shown narrower than 200 pt, the conversation card narrower than
    /// 400 pt or the right card outside 320 to 520 pt.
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
        for width in stride(from: 1440, through: narrowest, by: -10) {
            window.setContentSize(NSSize(width: width, height: 800))
            window.layoutIfNeeded()
            faults += Self.faults(of: split, at: width)
        }

        // Assert
        #expect(faults == [])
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
        let right = { split.rightCardItem.viewController.view.frame.width }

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

    /// The window's minimum content width holds the rail, the list pane at 200 pt, the conversation card at 400 pt and the
    /// right card at 320 pt.
    @Test func windowMinimumHoldsEveryPaneAtItsMinimum() throws {
        // Arrange
        let (scene, _, window) = try Self.window(width: 1440)
        defer { withExtendedLifetime(scene) {} }

        // Act
        let minimum = window.contentMinSize.width

        // Assert
        #expect(minimum >= FabricMetric[.railWidth] + 200 + 400 + 320)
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

    /// What breaks a limit in `split` at window width `width`.
    static func faults(of split: MainSplitViewController, at width: CGFloat) -> [String] {
        var faults: [String] = []
        let list = split.listItem.viewController.view.frame.width
        if !split.listItem.isCollapsed, list < 200 - 0.5 {
            faults.append("\(Int(width)): the list pane is \(list) wide")
        }
        let conversation = split.conversationItem.viewController.view.frame.width
        if conversation < 400 - 0.5 {
            faults.append("\(Int(width)): the conversation card is \(conversation) wide")
        }
        let right = split.rightCardItem.viewController.view.frame.width
        if !split.rightCardItem.isCollapsed, right < 320 - 0.5 || right > 520 + 0.5 {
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
