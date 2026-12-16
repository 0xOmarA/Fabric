import AppKit
import FabricAppRole
import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The resizable panes of the main window keep their limits on the paths AppKit takes (DESIGN.md 3.3.3): a divider drag
/// goes through the split view's delegate (`constrainSplitPosition`) and then the items' own limits as the split view
/// sets the position; a window resize goes through the items' constraints. The list pane is never narrower than 181 pt
/// in either view (Slack's sidebar stops shrinking), the right card (a thread or a profile) stays at least 320 pt
/// and the conversation card keeps 400 pt. As the window narrows the right card takes the conversation card's place
/// first, then the list pane collapses, and widening brings them back in the other order; the window's own minimum is the rail
/// and the conversation card at its minimum, narrow enough to share a 14-inch screen side by side (756 pt).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ShellPaneLimitsTests {
    /// Real divider drags clamp at each limit and keep a position inside them.
    @Test func listPaneDragsClampAtBothLimits() throws {
        // Arrange
        let (scene, controller, window) = try AppScene.showingShell(width: 1440)
        defer { withExtendedLifetime(scene) {} }
        let split = controller.split
        window.layoutIfNeeded()

        // Act
        let widths = [180, 60, 230, 451, 500].map { (proposed: CGFloat) -> CGFloat in
            Self.drag(divider: 0, to: proposed, in: split, window: window)
            return split.listItem.viewController.view.frame.width
        }

        // Assert
        #expect(widths == [181, 181, 230, 451, 451])
        #expect(split.listItem.isCollapsed == false)
    }

    /// Narrowing the window from 1440 pt to its minimum, 10 pt at a time, and widening it back, with the list pane shown
    /// in either view and with the right card open, never leaves the list pane shown narrower than 181 pt, the
    /// conversation card narrower than 400 pt or the right card narrower than 320 pt; the right card never closes: it
    /// takes the conversation card's place before the list pane collapses, and is back beside it at 1440 pt.
    @Test(arguments: [false, true])
    func windowResizeNeverSqueezesAPane(rightCard: Bool) throws {
        // Arrange
        let (scene, controller, window) = try AppScene.showingShell(width: 1440)
        defer { withExtendedLifetime(scene) {} }
        let split = controller.split
        if rightCard {
            split.preferredRightCardWidth = 800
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

    /// The same divider reaches 600 pt when asked, then stops widening only at the conversation's 400 pt minimum.
    @Test(arguments: [(CGFloat(1440), CGFloat(637), false), (1800, 911, false), (1440, 637, true)])
    func rightCardWidensUntilTheConversationReachesItsMinimum(windowWidth: CGFloat, maximum: CGFloat, rightToLeft: Bool) throws {
        // Arrange
        let (scene, controller, window) = try AppScene.showingShell(width: windowWidth)
        defer { withExtendedLifetime(scene) {} }
        let split = controller.split
        if rightToLeft {
            WindowShellTests.give(.rightToLeft, to: controller.shell.field)
        }
        split.showRightCard(true)
        window.layoutIfNeeded()
        let divider = split.splitViewItems.count - 2
        let right = { controller.shell.rightCard.card.frame.width }
        let conversation = { controller.shell.conversationCard.card.frame.width }
        let splitWidth = split.splitView.bounds.width

        // Act
        Self.drag(divider: divider, to: splitWidth - 250, in: split, window: window)
        let narrowed = right()
        Self.drag(divider: divider, to: splitWidth - split.trailingGutter - 600, in: split, window: window)
        let widened = right()
        Self.drag(divider: divider, to: 0, in: split, window: window)
        let atLimit = (right: right(), conversation: conversation(), sidebar: split.listItem.viewController.view.frame.width)

        // Assert
        #expect(narrowed == 320)
        #expect(widened == 600)
        #expect(atLimit.right == maximum)
        #expect(atLimit.conversation == 400)
        #expect(atLimit.sidebar == MainSplitViewController.listWidth(forWindowWidth: windowWidth))
    }

    /// Resizing temporarily takes width from a wide card. Closing, reopening, and making a new window over the same
    /// preferences all use the chosen width again; the first open layout already has the correct width.
    @Test func wideRightCardKeepsItsChosenWidth() throws {
        // Arrange
        let (scene, controller, window) = try AppScene.showingShell(width: 1800)
        let split = controller.split
        split.showRightCard(true)
        let initial = controller.shell.rightCard.card.frame.width
        let divider = split.splitViewItems.count - 2

        // Act
        Self.drag(divider: divider, to: split.splitView.bounds.width - split.trailingGutter - 760, in: split, window: window)
        split.rememberRightCardWidthAfterDrag(from: initial)
        window.setContentSize(NSSize(width: 1200, height: 900))
        window.layoutIfNeeded()
        let narrowed = (right: controller.shell.rightCard.card.frame.width, conversation: controller.shell.conversationCard.card.frame.width)
        window.setContentSize(NSSize(width: 1800, height: 900))
        window.layoutIfNeeded()
        let widened = controller.shell.rightCard.card.frame.width
        split.showRightCard(false)
        split.showRightCard(true)
        let reopened = controller.shell.rightCard.card.frame.width
        let next = MainWindowController(parts: scene.parts)
        let nextWindow = try #require(next.window)
        next.present()
        nextWindow.setContentSize(NSSize(width: 1800, height: 900))
        nextWindow.layoutIfNeeded()
        let opening = next.split.rightCardOpeningWidth
        next.split.showRightCard(true)
        let restored = next.shell.rightCard.card.frame.width

        // Assert
        #expect(narrowed.right == 455)
        #expect(narrowed.conversation == 400)
        #expect(scene.preferences.rightCardWidth == 760)
        #expect(widened == 760)
        #expect(reopened == 760)
        #expect(opening == 760)
        #expect(restored == 760)
    }

    /// A second defaults reader opens at the width previously written, and invalid values use the default.
    @Test func rightCardWidthIsStoredInWindowDefaults() throws {
        // Arrange
        let defaults = try #require(UserDefaults(suiteName: try TestScratch.newDefaultsDomain(named: "right-card-width")))
        let first = DefaultsWindowPreferences(defaults: defaults)

        // Act
        let initial = first.rightCardWidth
        first.rightCardWidth = 760
        let another = DefaultsWindowPreferences(defaults: defaults)
        let read = another.rightCardWidth
        first.rightCardWidth = 200

        // Assert
        #expect(initial == nil)
        #expect(read == 760)
        #expect(another.rightCardWidth == nil)
    }

    /// The window's minimum content width is the rail, which holds the spaces, and the conversation card at its 400 pt, which
    /// leaves Fabric room to share a 14-inch MacBook's screen side by side with another app (756 pt).
    @Test func windowMinimumIsTheRailAndTheConversation() throws {
        // Arrange
        let (scene, _, window) = try AppScene.showingShell(width: 1440)
        defer { withExtendedLifetime(scene) {} }

        // Act
        let minimum = window.contentMinSize.width

        // Assert
        #expect(minimum == FabricMetric[.railWidth] + MainSplitViewController.contentMinimum)
        #expect(minimum <= 756)
    }

    /// The DMs page widens the list pane to its share of the window and follows the window; leaving it gives Home back the
    /// width it was resized to.
    @Test func directMessagesPageWidensTheListAndGivesHomeItsWidthBack() throws {
        // Arrange
        let (scene, controller, window) = try AppScene.showingShell(width: 1440)
        defer { withExtendedLifetime(scene) {} }
        let split = controller.split
        let list = { split.listItem.viewController.view.frame.width }
        split.resizeList(by: -1)
        window.layoutIfNeeded()
        let home = list()

        // Act
        split.showDirectMessagesLayout(true)
        window.layoutIfNeeded()
        let wide = (list(), MainSplitViewController.directMessagesWidth(forWindowWidth: split.windowWidth))
        window.setContentSize(NSSize(width: 1300, height: 900))
        window.layoutIfNeeded()
        let followed = (list(), MainSplitViewController.directMessagesWidth(forWindowWidth: split.windowWidth))
        split.showDirectMessagesLayout(false)
        window.layoutIfNeeded()

        // Assert
        #expect(wide.0 == wide.1)
        #expect(wide.0 > home)
        #expect(followed.0 == followed.1)
        #expect(followed.0 < wide.0)
        #expect(list() == home)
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
        if !split.listItem.isCollapsed, list < MainSplitViewController.listMinimum - 0.5 {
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
        if !split.rightCardItem.isCollapsed, !split.rightCardStacked, right < 320 - 0.5 {
            faults.append("\(Int(width)): the right card is \(right) wide")
        }
        return faults
    }
}

extension AppScene {
    /// A real window with its split view laid out at the requested size, without starting a session.
    static func showingShell(width: CGFloat = 1440, height: CGFloat = 900) throws -> (AppScene, MainWindowController, NSWindow) {
        let scene = try AppScene()
        let controller = MainWindowController(parts: scene.parts)
        let window = try #require(controller.window)
        controller.present()
        window.setContentSize(NSSize(width: width, height: height))
        window.layoutIfNeeded()
        return (scene, controller, window)
    }
}
