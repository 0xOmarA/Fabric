package import AppKit
internal import FabricPresentation

/// The split view of the main window (DESIGN.md 3.3.3, 2.9.6): a clear divider 0 pt thick whose drag area covers the
/// 8 pt gutter, so the field shows between the list pane and the cards and nothing of the divider is drawn.
package final class ShellSplitView: NSSplitView {
    /// The divider takes no width: the gutters are the cards' insets.
    override package var dividerThickness: CGFloat {
        0
    }

    /// Nothing is drawn for a divider.
    override package func drawDivider(in rect: NSRect) {}

}

/// Who collapsed the list pane, which decides whether closing the right card brings it back (3.3.3).
nonisolated package enum ListPaneCollapse: Sendable, Hashable {
    /// The list pane shows.
    case shown
    /// The shell collapsed it to keep the conversation card's 400 pt when the right card opened below 1100 pt.
    case automatic
    /// The person collapsed it (Show Sidebar, ⌃⌘S, or the window's own collapse).
    case byPerson
    /// Search's results took its place, as Slack's results replace the sidebar (DESIGN.md 3.6.3); it comes back when
    /// search closes.
    case search
    /// The window narrowed until the list pane at its 200 pt and the conversation card at its 400 pt no longer fit; it
    /// comes back when the window is wide enough again.
    case narrowWindow
}

/// The main window's three split items (DESIGN.md 3.3.3, ES 1.8.2 as CR-W14-1 revises it): the list pane, the
/// conversation card and the right card, which holds a thread or a profile and is content, not an inspector.
///
/// Every item is a plain split item, the list pane included: Slack's list pane is its own panel, so it is never the
/// system's sidebar item, which AppKit wraps in Liquid Glass with a titlebar separator (2.9.3: no glass on the list
/// pane). With no sidebar item AppKit answers no `toggleSidebar(_:)` anywhere in the window, so View › Show Sidebar is
/// Fabric's own `toggleListPane(_:)` action, which the shell's menu responder carries to `toggleListPane()` whatever
/// has focus.
///
/// The list pane is 260 pt by default in the Home list and 380 pt in the DMs view, as Slack's DMs list is about half as
/// wide again as its Home sidebar (sidebar/008 and 009); each view keeps the width it was last dragged to. Either is
/// 200 to 420 pt: as Slack's sidebar, the pane stops at 200 pt however far a drag goes, and a window resize that
/// cannot keep it at 200 pt collapses it rather than squeezing its rows (`canCollapseFromWindowResize`).
/// NSSplitViewController has no implementation of `splitView(_:constrainSplitPosition:ofSubviewAt:)` or
/// `splitView(_:effectiveRect:forDrawnRect:ofDividerAt:)` at run time (P6, 4.2), so the overrides never call `super`. Below 1100 pt of window width, opening
/// the right card collapses the list pane so the conversation card keeps 400 pt; closing the card brings the pane back
/// only when the shell collapsed it.
///
/// The split keeps no autosaved arrangement: every window opens with 3.3.3's widths and the right card closed, so a
/// launch, a test and a render never inherit another window's divider positions.
///
/// ```swift
/// let split = MainSplitViewController(list: listPane, conversation: conversationCard, right: rightCard)
/// split.showRightCard(true)
/// ```
package final class MainSplitViewController: NSSplitViewController {
    /// The list pane's item.
    package let listItem: NSSplitViewItem
    /// The conversation card's item.
    package let conversationItem: NSSplitViewItem
    /// The right card's item, collapsed until a thread or a profile opens.
    package let rightCardItem: NSSplitViewItem
    /// Who collapsed the list pane.
    package private(set) var listCollapse = ListPaneCollapse.shown
    /// The list pane's width when search's results took its place, which the toolbar's field keeps its place by.
    package private(set) var listWidthBeforeSearch: CGFloat = 0
    /// Called after the layout changed, so the shell places its cards and corners again.
    package var layoutChanged: () -> Void = {}
    /// The window's width, which the shell gives the split at each layout (the 1100 pt rule reads it).
    package var windowWidth: CGFloat = 0
    /// The field the trailing card leaves before the window's trailing edge, which the shell gives the split at each
    /// layout: `cardGutter` while the cards float, 0 edge to edge. The right card's item holds it beside the card (the
    /// card insets itself by it, `CardInsets`), so the item is the card's width and this gutter, and the card itself is
    /// `rightCardWidth` wide when it opens and 320 to 520 pt (3.3.3; K8 read 396 pt on 2026-11-18 when the item alone
    /// was 400).
    package var trailingGutter: CGFloat = FabricMetric[.cardGutter] {
        didSet {
            if trailingGutter != oldValue {
                applyRightCardLimits()
            }
        }
    }
    /// The observation of the split view's item resizes.
    private var resizes: NotificationObservation?
    /// Whether the right card takes the conversation card's place: the window is too narrow for both at their minimums
    /// (400 and 320 pt), so the thread or the profile shows where the conversation was, as Slack's narrow window shows
    /// a thread, until the card closes (its close button, Escape) or the window is wide enough for both again.
    package private(set) var rightCardStacked = false
    /// The view of the list the pane shows, which picks its width.
    package private(set) var listView = ListPaneWidthKind.home
    /// The width each view of the list was last given, by dragging or by default.
    private var listWidths: [ListPaneWidthKind: CGFloat] = [.home: MainSplitViewController.listWidth, .directMessages: MainSplitViewController.directMessagesListWidth]

    /// The list pane's default width.
    package static let listWidth = MetricToken.listWidth.numbers[0]
    /// The list pane's default width in the DMs view.
    package static let directMessagesListWidth = MetricToken.listWidth.numbers[3]
    /// The narrowest the list pane can be, Slack's sidebar minimum: a drag stops here.
    package static let listMinimum = MetricToken.listWidth.numbers[1]
    /// The widest the list pane can be dragged.
    package static let listMaximum = MetricToken.listWidth.numbers[2]
    /// The narrowest the conversation card can be.
    package static let contentMinimum = FabricMetric[.contentMinimum]
    /// The right card's default width.
    package static let rightCardWidth = MetricToken.rightCardWidth.numbers[0]
    /// The right card's range.
    package static let rightCardRange = MetricToken.rightCardWidth.numbers[1]...MetricToken.rightCardWidth.numbers[2]
    /// The window width below which opening the right card collapses the list pane.
    package static let listCollapseWidth = FabricMetric[.listCollapseWidth]
    /// The right card's holding priority beside the conversation card: AppKit's default for a plain item.
    package static let rightCardHolding = NSLayoutConstraint.Priority(rawValue: 250)
    /// Half the gutter: the drag area reaches this far either side of a divider.
    package static let dragReach = FabricMetric[.cardGutter] / 2

    /// Items over `list`, `conversation` and `right`.
    package init(list: NSViewController, conversation: NSViewController, right: NSViewController) {
        listItem = NSSplitViewItem(viewController: list)
        conversationItem = NSSplitViewItem(viewController: conversation)
        rightCardItem = NSSplitViewItem(viewController: right)
        super.init(nibName: nil, bundle: nil)
        splitView = ShellSplitView()
        splitView.isVertical = true
        listItem.minimumThickness = Self.listMinimum
        listItem.maximumThickness = Self.listMaximum
        listItem.preferredThicknessFraction = NSSplitViewItem.unspecifiedDimension
        listItem.canCollapse = true
        listItem.canCollapseFromWindowResize = true
        listItem.holdingPriority = NSLayoutConstraint.Priority(rawValue: 260)
        listItem.titlebarSeparatorStyle = .none
        conversationItem.automaticallyAdjustsSafeAreaInsets = false
        conversationItem.minimumThickness = Self.contentMinimum
        conversationItem.titlebarSeparatorStyle = .none
        rightCardItem.canCollapse = true
        rightCardItem.titlebarSeparatorStyle = .none
        addSplitViewItem(listItem)
        addSplitViewItem(conversationItem)
        addSplitViewItem(rightCardItem)
        rightCardItem.isCollapsed = true
        applyRightCardLimits()
    }

    /// The right card's item limits: beside the conversation card the card's 320 to 520 pt, in its place the
    /// conversation card's 400 pt at least; either with the trailing gutter the item holds after the card.
    private func applyRightCardLimits() {
        if rightCardStacked {
            rightCardItem.minimumThickness = Self.contentMinimum + trailingGutter
            rightCardItem.maximumThickness = NSSplitViewItem.unspecifiedDimension
        } else {
            rightCardItem.minimumThickness = Self.rightCardRange.lowerBound + trailingGutter
            rightCardItem.maximumThickness = Self.rightCardRange.upperBound + trailingGutter
        }
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The cards follow every layout pass of the controller's view, and every resize of the split view's items (a card
    /// opening or closing, the list pane collapsing, a divider drag), which the split view arranges without laying the
    /// controller's view out again.
    override package func viewDidLoad() {
        super.viewDidLoad()
        resizes = NotificationObservation(center: .default, names: [NSSplitView.didResizeSubviewsNotification], object: splitView, delivery: .duringPost) {
            [weak self] in
            self?.itemsResized()
        }
    }

    /// The cards follow every layout pass; the list pane's item clips to its bounds.
    override package func viewDidLayout() {
        super.viewDidLayout()
        clipListPane()
        layoutChanged()
    }

    /// The list pane's item clips to its bounds, so nothing a row draws (the selected pill's fill) reaches past the
    /// pane into the gutter.
    private func clipListPane() {
        guard let index = splitViewItems.firstIndex(where: { $0 === listItem }), splitView.arrangedSubviews.indices.contains(index) else {
            return
        }
        splitView.arrangedSubviews[index].clipsToBounds = true
    }

    /// The split view resized its items.
    private func itemsResized() {
        clipListPane()
        layoutChanged()
    }

    /// The list pane's divider stops at the pane's limits (3.3.3); every other position is the one proposed (the items'
    /// own limits apply after this).
    override package func splitView(_ splitView: NSSplitView, constrainSplitPosition proposedPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        guard dividerIndex == 0, !listItem.isCollapsed else {
            return proposedPosition
        }
        return Self.constrainedListWidth(proposedPosition)
    }

    /// The drag area: 8 pt centred on each divider, over the gutter.
    override package func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int)
        -> NSRect
    {
        drawnRect.insetBy(dx: -Self.dragReach, dy: 0)
    }

    /// Where a drag of the list pane's divider to `proposed` ends: within 200 to 420 pt, as Slack's sidebar stops at its
    /// minimum.
    package static func constrainedListWidth(_ proposed: CGFloat) -> CGFloat {
        min(max(proposed, listMinimum), listMaximum)
    }

    /// The sidebar's width from a keyboard step, clamped to the split view's usable divider range.
    private func keyboardListWidth(by direction: CGFloat) -> CGFloat? {
        guard !listItem.isCollapsed else { return nil }
        let width = listItem.viewController.view.frame.width
        let minimum = max(Self.listMinimum, splitView.minPossiblePositionOfDivider(at: 0))
        let maximum = min(Self.listMaximum, splitView.maxPossiblePositionOfDivider(at: 0))
        guard width > 0, maximum >= minimum else { return nil }
        return min(max(width + direction * 12, minimum), maximum)
    }

    /// Whether the divider can move one keyboard step in this direction.
    package func canResizeList(by direction: CGFloat) -> Bool {
        guard let width = keyboardListWidth(by: direction) else { return false }
        return abs(width - listItem.viewController.view.frame.width) > 0.5
    }

    /// Moves the same split divider a pointer drag uses.
    package func resizeList(by direction: CGFloat) {
        guard let width = keyboardListWidth(by: direction), canResizeList(by: direction) else { return }
        splitView.setPosition(width, ofDividerAt: 0)
        let actual = listItem.viewController.view.frame.width
        if actual > 0 { listWidths[listView] = actual }
        layoutChanged()
    }

    /// Fits the panes into a split view `width` wide, as the window narrows or widens (3.3.3), so no pane is ever
    /// squeezed below its minimum: narrowing first stacks an open right card in the conversation card's place, while the
    /// list pane, the conversation card and the right card no longer fit at 200, 400 and 320 pt, then collapses the list
    /// pane, while it and the conversation card's 400 pt no longer fit; widening brings the list pane back first, then
    /// the right card beside the conversation. Only what the window took away comes back. The shell calls it before it
    /// sizes the split view.
    package func fitPanes(width: CGFloat) {
        guard width > 0 else {
            return
        }
        let card = Self.rightCardRange.lowerBound + trailingGutter
        let content = Self.contentMinimum
        let list = Self.listMinimum
        if !rightCardItem.isCollapsed, !rightCardStacked, width < (listItem.isCollapsed ? 0 : list) + content + card {
            stackRightCard(true)
        }
        if !listItem.isCollapsed, width < list + content {
            listCollapse = .narrowWindow
            listItem.isCollapsed = true
        }
        if listCollapse == .narrowWindow, width >= list + content + (rightCardItem.isCollapsed || rightCardStacked ? 0 : card) {
            listCollapse = .shown
            listItem.isCollapsed = false
        }
        if rightCardStacked, width >= (listItem.isCollapsed ? 0 : list) + content + card {
            stackRightCard(false)
        }
    }

    /// Puts the right card in the conversation card's place, filling it, or back beside the conversation card within its
    /// 320 to 520 pt.
    private func stackRightCard(_ stacked: Bool) {
        guard stacked != rightCardStacked else {
            return
        }
        rightCardStacked = stacked
        if stacked {
            // In the conversation card's place the card is held as the conversation card is: at least 400 pt, and the
            // pane that takes the window's extra width rather than the list pane.
            applyRightCardLimits()
            rightCardItem.holdingPriority = conversationItem.holdingPriority
            conversationItem.canCollapse = true
            conversationItem.isCollapsed = true
        } else {
            conversationItem.isCollapsed = false
            conversationItem.canCollapse = false
            rightCardItem.holdingPriority = Self.rightCardHolding
            applyRightCardLimits()
        }
    }

    /// Opens or closes the right card. Opening it in a window narrower than 1100 pt collapses the list pane first, so
    /// the conversation card keeps its 400 pt; in a window too narrow for both cards the right card takes the
    /// conversation card's place (`rightCardStacked`). Closing it brings the conversation card back, and the list pane
    /// only when that collapse was the shell's. Either way the split is laid out at once, so the conversation takes its
    /// new width while the caller still knows which message it opened or closed a thread for (the conversation keeps
    /// that message where it was, the owner's report of 2026-11-17).
    package func showRightCard(_ shown: Bool) {
        guard shown else {
            stackRightCard(false)
            rightCardItem.isCollapsed = true
            if listCollapse == .automatic {
                listCollapse = .shown
                listItem.isCollapsed = false
            }
            splitView.layoutSubtreeIfNeeded()
            return
        }
        if !listItem.isCollapsed, windowWidth < Self.listCollapseWidth {
            listCollapse = .automatic
            listItem.isCollapsed = true
        }
        rightCardItem.isCollapsed = false
        fitPanes(width: splitView.bounds.width)
        guard !rightCardStacked else {
            return
        }
        splitView.layoutSubtreeIfNeeded()
        let index = splitViewItems.count - 2
        splitView.setPosition(splitView.bounds.width - Self.rightCardWidth - trailingGutter, ofDividerAt: index)
    }

    /// Shows the list pane at the width of `view` (the Home list's or the DMs view's), keeping the width the view it
    /// leaves had, so each view returns at the width it was last dragged to; a collapsed pane only takes note.
    package func showListView(_ view: ListPaneWidthKind) {
        guard view != listView else {
            return
        }
        if !listItem.isCollapsed {
            let current = listItem.viewController.view.frame.width
            if current > 0 {
                listWidths[listView] = current
            }
        }
        listView = view
        guard !listItem.isCollapsed, listItem.viewController.view.frame.width > 0, let width = listWidths[view] else {
            return
        }
        splitView.layoutSubtreeIfNeeded()
        splitView.setPosition(min(max(width, Self.listMinimum), Self.listMaximum), ofDividerAt: 0)
        layoutChanged()
    }

    /// Whether the right card is open.
    package var isRightCardShown: Bool {
        !rightCardItem.isCollapsed
    }

    /// Search's results take the list pane's place (3.6.3): a shown pane is hidden until `restoreListAfterSearch()`; a
    /// pane already collapsed stays as it is.
    package func hideListForSearch() {
        guard !listItem.isCollapsed else {
            return
        }
        listWidthBeforeSearch = listItem.viewController.view.frame.width
        listCollapse = .search
        listItem.isCollapsed = true
    }

    /// Search closed: the list pane search hid comes back at its width. A pane the person showed or hid meanwhile
    /// stays as they left it.
    package func restoreListAfterSearch() {
        guard listCollapse == .search else {
            return
        }
        listCollapse = .shown
        listItem.isCollapsed = false
    }

    /// Show Sidebar: the person collapses or shows the list pane.
    package func toggleListPane() {
        let collapse = !listItem.isCollapsed
        listCollapse = collapse ? .byPerson : .shown
        listItem.isCollapsed = collapse
    }
}

/// The view of the list the pane shows, which decides its width (DESIGN.md 3.3.3, 3.5.5).
nonisolated package enum ListPaneWidthKind: Sendable, Hashable {
    /// The Home list, of the whole account or a space: 260 pt.
    case home
    /// The DMs view, Slack's wider list with previews: 380 pt.
    case directMessages
}
