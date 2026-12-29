package import AppKit
internal import FabricCore
internal import FabricComponents
internal import FabricPresentation

/// Who collapsed the list pane, which decides whether closing the right card brings it back (3.3.3).
nonisolated package enum ListPaneCollapse: Sendable, Hashable {
    case shown
    /// The person collapsed it (Show Sidebar, ⌃⌘S, or the window's own collapse).
    case byPerson
    /// Search's results took its place, as Slack's results replace the sidebar (DESIGN.md 3.6.3); it comes back when
    /// search closes.
    case search
    /// The window narrowed until the list pane at its 181 pt and the conversation card at its 400 pt no longer fit; it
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
/// The list pane opens at Slack's sidebar width for the window, 24% of the width beside the rail and the gutter
/// (`listWidth(forWindowWidth:)`), and keeps that share as the window resizes, as Slack's sidebar does, until the person
/// drags its divider or moves it from the keyboard. It is 181 to 451 pt, its rims included: as Slack's sidebar, the
/// pane stops at 181 pt however far a drag goes, and a window resize that cannot keep it at 181 pt collapses it rather
/// than squeezing its rows (`canCollapseFromWindowResize`).
/// NSSplitViewController has no implementation of `splitView(_:constrainSplitPosition:ofSubviewAt:)` or
/// `splitView(_:effectiveRect:forDrawnRect:ofDividerAt:)` at run time (P6, 4.2), so the overrides never call `super`. Below 1100 pt of window width, opening
/// the right card collapses the list pane so the conversation card keeps 400 pt; closing the card brings the pane back
/// only when the shell collapsed it.
///
/// Every window starts with the right card closed. The window remembers the width the person dragged it to separately
/// from the current arrangement, which can narrow the card or stack it as the available space changes.
///
/// ```swift
/// let split = MainSplitViewController(list: listPane, conversation: conversationCard, right: rightCard)
/// split.showRightCard(true)
/// ```
package final class MainSplitViewController: NSSplitViewController {
    package let listItem: NSSplitViewItem
    package let conversationItem: NSSplitViewItem
    /// The right card's item, collapsed until a thread or a profile opens.
    package let rightCardItem: NSSplitViewItem
    /// Who collapsed the list pane.
    package private(set) var listCollapse = ListPaneCollapse.shown
    /// Activity has its own width and collapses to a single detail below its split breakpoint.
    private var activityDetail: Bool?
    private var preferredActivityWidth: CGFloat?
    private static let activitySplitMinimum: CGFloat = 800
    private static let activityFeedMinimum: CGFloat = 360
    private static let activityFeedMaximum: CGFloat = 760
    private var previousListCollapse: ListPaneCollapse?
    private var previousListWidth: CGFloat = 0
    private var liveListWidth: NSLayoutConstraint?
    private var liveRightWidth: NSLayoutConstraint?
    private var liveResizeEnd: NotificationObservation?
    /// Whether the list pane holds the DMs page, which opens wider than Home's sidebar (`directMessagesShare`).
    package private(set) var directMessagesLayout = false
    /// Whether the DMs page's pane keeps its share of the window: until the person drags its divider there.
    private var directMessagesFollowsWindow = true
    /// The Home sidebar's width and whether it followed the window, kept while the DMs page shows.
    private var homeListWidth: (width: CGFloat, follows: Bool)?
    /// Whether the list pane keeps Slack's share of the window (`listWidth(forWindowWidth:)`) as the window resizes, as
    /// Slack's sidebar does: until the person sets its width, by dragging its divider or moving it from the keyboard.
    package private(set) var listFollowsWindow = true
    /// Called after the layout changed, so the shell places its cards and corners again.
    package var layoutChanged: () -> Void = {}
    /// The window's width, which the shell gives the split at each layout (the 1100 pt rule reads it).
    package var windowWidth: CGFloat = 0
    /// The field the trailing card leaves before the window's trailing edge, which the shell gives the split at each
    /// layout: `cardGutter` while the cards float, 0 edge to edge. The right card's item holds it beside the card (the
    /// card insets itself by it, `CardInsets`), so the item is the card's width and this gutter, and the card itself is
    /// 320 pt or wider beside the conversation, with a default of 400 pt (3.3.3).
    package var trailingGutter: CGFloat = FabricMetric.cardGutter {
        didSet {
            if trailingGutter != oldValue {
                applyRightCardLimits()
            }
        }
    }
    private var resizes: NotificationObservation?
    /// Whether the right card takes the conversation card's place: the window is too narrow for both at their minimums
    /// (400 and 320 pt), so the thread or the profile shows where the conversation was, as Slack's narrow window shows
    /// a thread, until the card closes (its close button, Escape) or the window is wide enough for both again.
    package private(set) var rightCardStacked = false
    /// AppKit can synchronously report intermediate item placements while exchanging the two cards.
    private var exchangingRightCard = false
    /// The card width last chosen by the person, before any limit imposed by today's window width; nil keeps Slack's
    /// share of the window (`rightCardWidth(forWindowWidth:)`).
    package var preferredRightCardWidth: CGFloat?
    /// Whether the right card docks as Slack's split view does, which takes its own share of the window.
    package var rightCardDocks = false {
        didSet {
            guard rightCardDocks != oldValue else { return }
            fitRightCardWidth()
        }
    }
    /// The docked card's width the person dragged to while it showed, kept apart from the thread pane's.
    private var preferredDockedWidth: CGFloat?
    /// Saves a newly chosen card width in the window's preferences.
    package var rightCardWidthChanged: (CGFloat) -> Void = { _ in }
    /// Told when the right card moves into the conversation card's place or back beside it.
    package var rightCardStackChanged: (Bool) -> Void = { _ in }
    /// The card's width when AppKit began dragging its divider, excluding the trailing gutter.
    private var rightCardWidthBeforeDrag: CGFloat?

    /// The list pane's default width.
    package static let listWidth: CGFloat = 260
    /// The narrowest the list pane can be, Slack's sidebar minimum: a drag stops here.
    package static let listMinimum: CGFloat = 181
    /// The widest the list pane can be dragged.
    package static let listMaximum: CGFloat = 451
    /// The narrowest the conversation card can be.
    package static let contentMinimum: CGFloat = 400
    /// The right card's minimum width when it sits beside the conversation.
    package static let rightCardMinimum: CGFloat = 320
    /// The right card yields space before the conversation or the list when the window narrows.
    package static let rightCardHolding = NSLayoutConstraint.Priority(rawValue: 250)
    /// Half the gutter: the drag area reaches this far either side of a divider.
    package static let dragReach = FabricMetric.cardGutter / 2

    /// Items over `list`, `conversation` and `right`.
    package init(list: NSViewController, conversation: NSViewController, right: NSViewController) {
        listItem = NSSplitViewItem(viewController: list)
        conversationItem = NSSplitViewItem(viewController: conversation)
        rightCardItem = NSSplitViewItem(viewController: right)
        super.init(nibName: nil, bundle: nil)
        let split = RightCardPlacement.ClearSplitView()
        split.dividerTrackingEnded = { [weak self] in
            guard let self, let previousWidth = self.rightCardWidthBeforeDrag else {
                return
            }
            self.rightCardWidthBeforeDrag = nil
            self.rememberRightCardWidthAfterDrag(from: previousWidth)
        }
        splitView = split
        splitView.isVertical = true
        listItem.minimumThickness = Self.listMinimum
        listItem.maximumThickness = Self.listMaximum
        listItem.preferredThicknessFraction = NSSplitViewItem.unspecifiedDimension
        listItem.canCollapse = true
        listItem.canCollapseFromWindowResize = true
        listItem.collapseBehavior = .useConstraints
        listItem.holdingPriority = NSLayoutConstraint.Priority(rawValue: 260)
        listItem.titlebarSeparatorStyle = .none
        conversationItem.automaticallyAdjustsSafeAreaInsets = false
        conversationItem.minimumThickness = Self.contentMinimum
        conversationItem.collapseBehavior = .useConstraints
        conversationItem.holdingPriority = NSLayoutConstraint.Priority(rawValue: 251)
        conversationItem.titlebarSeparatorStyle = .none
        rightCardItem.canCollapse = true
        rightCardItem.holdingPriority = Self.rightCardHolding
        rightCardItem.titlebarSeparatorStyle = .none
        addSplitViewItem(listItem)
        addSplitViewItem(conversationItem)
        addSplitViewItem(rightCardItem)
        rightCardItem.isCollapsed = true
        applyRightCardLimits()
    }

    /// The right card's minimum is 320 pt beside the conversation and 400 pt in its place, plus the trailing gutter.
    private func applyRightCardLimits() {
        rightCardItem.minimumThickness = (rightCardStacked ? Self.contentMinimum : Self.rightCardMinimum) + trailingGutter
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
        configureListPane()
        layoutChanged()
    }

    /// The list pane's item clips drawing to its bounds and groups the list and its footer in accessibility order.
    /// As the footer gains or loses lines, the entire list pane still takes one place in the split view's tree.
    private func configureListPane() {
        guard let index = splitViewItems.firstIndex(where: { $0 === listItem }), splitView.arrangedSubviews.indices.contains(index) else {
            return
        }
        let pane = splitView.arrangedSubviews[index]
        pane.clipsToBounds = true
        if !pane.isAccessibilityElement() {
            pane.setAccessibilityRole(.group)
            pane.setAccessibilityElement(true)
        }
    }

    private func itemsResized() {
        guard !exchangingRightCard else { return }
        configureListPane()
        layoutChanged()
    }

    /// The list divider stops at the pane's limits. The right divider also leaves the conversation its minimum
    /// width, even when a drag proposes a position past the conversation's leading edge.
    override package func splitView(_ splitView: NSSplitView, constrainSplitPosition proposedPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        if dividerIndex == 0, !listItem.isCollapsed {
            if activityDetail == true {
                let width = min(max(proposedPosition, listItem.minimumThickness), listItem.maximumThickness)
                if (splitView as? RightCardPlacement.ClearSplitView)?.isTrackingDivider == true {
                    preferredActivityWidth = width
                }
                return width
            }
            if directMessagesLayout {
                if (splitView as? RightCardPlacement.ClearSplitView)?.isTrackingDivider == true {
                    directMessagesFollowsWindow = false
                }
                return min(max(proposedPosition, Self.listMinimum), listItem.maximumThickness)
            }
            if (splitView as? RightCardPlacement.ClearSplitView)?.isTrackingDivider == true {
                listFollowsWindow = false
            }
            return Self.constrainedListWidth(proposedPosition)
        }
        guard dividerIndex == splitViewItems.count - 2, isRightCardShown, !rightCardStacked else {
            return proposedPosition
        }
        if (splitView as? RightCardPlacement.ClearSplitView)?.isTrackingDivider == true, rightCardWidthBeforeDrag == nil {
            rightCardWidthBeforeDrag = rightCardItem.viewController.view.frame.width - trailingGutter
        }
        let width = splitView.bounds.width
        return min(max(proposedPosition, leadingWidth() + Self.contentMinimum), width - Self.rightCardMinimum - trailingGutter)
    }

    /// Remembers a change made by the right divider. Automatic layout never writes the preference.
    package func rememberRightCardWidthAfterDrag(from previousWidth: CGFloat) {
        guard isRightCardShown, !rightCardStacked else {
            return
        }
        let width = rightCardItem.viewController.view.frame.width - trailingGutter
        guard width >= Self.rightCardMinimum, width != previousWidth else {
            return
        }
        if rightCardDocks {
            preferredDockedWidth = width
            return
        }
        preferredRightCardWidth = width
        rightCardWidthChanged(width)
    }

    /// The combined width of the visible panes before the conversation, including search results when present.
    private func leadingWidth(atMinimum: Bool = false) -> CGFloat {
        splitViewItems.prefix { $0 !== conversationItem }.reduce(0) { width, item in
            guard !item.isCollapsed else {
                return width
            }
            return width + (atMinimum ? item.minimumThickness : max(item.minimumThickness, item.viewController.view.frame.width))
        }
    }

    /// Whether opening both cards would fit in the person's current window.
    private func rightCardFitsBesideConversation(in width: CGFloat) -> Bool {
        let placement = RightCardPlacement(conversationMinimum: Self.contentMinimum, cardMinimum: Self.rightCardMinimum, gutter: trailingGutter)
        return placement.fitsBesideConversation(in: width, preceding: leadingWidth(atMinimum: true))
    }

    /// The card width to prepare for before opening: the card takes the conversation's place, beside the list as Slack
    /// keeps its sidebar, if the two cannot fit together.
    package var rightCardOpeningWidth: CGFloat {
        let width = splitView.bounds.width - trailingGutter
        let openWidth = width - leadingWidth()
        guard rightCardFitsBesideConversation(in: splitView.bounds.width) else {
            return max(Self.contentMinimum, openWidth)
        }
        return max(Self.rightCardMinimum, min(openWidth - Self.contentMinimum, wantedRightCardWidth))
    }

    /// Gives the card its preferred width, or as much of it as fits beside the conversation after a resize.
    package func fitRightCardWidth(layoutNow: Bool = true) {
        guard !exchangingRightCard, isRightCardShown, !rightCardStacked else { return }
        if layoutNow { splitView.layoutSubtreeIfNeeded() }
        // Layout can hide the conversation again when a profile replaces
        // compact search results. Moving its divider then closes the profile.
        guard !conversationItem.isCollapsed else { return }
        let available = splitView.bounds.width - leadingWidth() - Self.contentMinimum - trailingGutter
        let width = max(Self.rightCardMinimum, min(wantedRightCardWidth, available))
        let current = rightCardItem.viewController.view.frame.width - trailingGutter
        guard abs(current - width) >= 0.5 else {
            return
        }
        splitView.setPosition(splitView.bounds.width - width - trailingGutter, ofDividerAt: splitViewItems.count - 2)
        if layoutNow { splitView.layoutSubtreeIfNeeded() }
    }

    /// The drag area: 8 pt centred on each divider, over the gutter.
    override package func splitView(_ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int)
        -> NSRect
    {
        drawnRect.insetBy(dx: -Self.dragReach, dy: 0)
    }

    /// Where a drag of the list pane's divider to `proposed` ends: within 181 to 451 pt, where Slack's sidebar stops, its
    /// rims included.
    private static func constrainedListWidth(_ proposed: CGFloat) -> CGFloat {
        min(max(proposed, listMinimum), listMaximum)
    }

    /// The share of the width beside the rail and the gutter that Slack's thread pane takes.
    private static let rightCardShare: CGFloat = 0.3037

    /// The right card's width in a window `windowWidth` wide while the person has not dragged it: `rightCardShare` of
    /// the width beside the tab rail and the trailing gutter, as Slack's thread pane keeps its share as the window resizes.
    private static func rightCardWidth(forWindowWidth windowWidth: CGFloat) -> CGFloat {
        let beside = windowWidth - FabricMetric.railWidth - FabricMetric.cardGutter
        return max((beside * rightCardShare).rounded(), rightCardMinimum)
    }

    /// The share of the width beside the rail and the gutter that Slack's split view takes, its card's leading gap included.
    private static let splitShare: CGFloat = 0.30

    /// The widest window in which Slack's split view halves the width beside the sidebar with the conversation.
    private static let splitHalvingWidth: CGFloat = 1200

    /// The docked card's width in a window `windowWidth` wide: Slack's split share, or in a narrower window half of what
    /// the sidebar leaves, less the gap before its card.
    package static func dockedCardWidth(forWindowWidth windowWidth: CGFloat) -> CGFloat {
        let beside = windowWidth - FabricMetric.railWidth - FabricMetric.cardGutter
        let split = windowWidth > splitHalvingWidth ? (beside * splitShare).rounded() : ((beside - (beside * listShare).rounded()) / 2).rounded(.down)
        return max(split - FabricMetric.cardGutter, rightCardMinimum)
    }

    /// The width the card asks for: the person's, else Slack's share of the window.
    private var wantedRightCardWidth: CGFloat {
        if rightCardDocks {
            return preferredDockedWidth ?? Self.dockedCardWidth(forWindowWidth: windowWidth)
        }
        return preferredRightCardWidth ?? Self.rightCardWidth(forWindowWidth: windowWidth)
    }

    /// The share of the window beside the rail and the trailing gutter that the list pane opens at.
    package static let listShare: CGFloat = 0.24

    /// The list pane's width when a window `windowWidth` wide opens: its leading rim and Slack's sidebar, `listShare` of
    /// the width beside the tab rail and the window's trailing gutter (295 px in a 1302 px window, 318 in a 1399 one), so
    /// the conversation starts where Slack's does, within the drag range.
    package static func listWidth(forWindowWidth windowWidth: CGFloat) -> CGFloat {
        let beside = windowWidth - FabricMetric.railWidth - FabricMetric.cardGutter
        return constrainedListWidth(FabricMetric.listPaneRim + (beside * listShare).rounded())
    }

    /// The share of the width beside the rail and the gutter that the DMs page's pane opens at, wider than Home's.
    package static let directMessagesShare: CGFloat = 0.38

    /// The DMs page's pane width in a window `windowWidth` wide: its rim and `directMessagesShare` of the width beside the
    /// tab rail and the trailing gutter, leaving the conversation its minimum.
    package static func directMessagesWidth(forWindowWidth windowWidth: CGFloat) -> CGFloat {
        let beside = windowWidth - FabricMetric.railWidth - FabricMetric.cardGutter
        let width = FabricMetric.listPaneRim + (beside * directMessagesShare).rounded()
        return max(min(width, beside - contentMinimum), listMinimum)
    }

    /// Shows the DMs page's wider pane, or gives the list pane back to Home's sidebar at the width it had.
    package func showDirectMessagesLayout(_ shown: Bool) {
        guard shown != directMessagesLayout else { return }
        let saved = selectSidebarMode(shown, leavingWidth: listItem.viewController.view.frame.width)
        fitSidebar(restoring: saved)
    }

    /// Changes the independent widths of Home and DMs without placing the divider.
    private func selectSidebarMode(_ shown: Bool, leavingWidth: CGFloat) -> CGFloat? {
        directMessagesLayout = shown
        if shown {
            homeListWidth = (leavingWidth, listFollowsWindow)
            directMessagesFollowsWindow = true
            return nil
        }
        defer { homeListWidth = nil }
        guard let home = homeListWidth, !home.follows else { return nil }
        return Self.constrainedListWidth(home.width)
    }

    /// Restores a manually selected width, or fits the selected mode's automatic width, in one AppKit layout.
    private func fitSidebar(restoring width: CGFloat?) {
        listItem.maximumThickness = directMessagesLayout
            ? max(Self.listMaximum, windowWidth - FabricMetric.railWidth - Self.contentMinimum) : Self.listMaximum
        if let width, !listItem.isCollapsed, width >= Self.listMinimum {
            positionList(at: width, layoutNow: false)
            return
        }
        fitListToWindow(layoutNow: false)
    }

    /// The sidebar's width from a keyboard step, clamped to the split view's usable divider range.
    private func keyboardListWidth(by direction: Int) -> CGFloat? {
        guard !listItem.isCollapsed else { return nil }
        let width = listItem.viewController.view.frame.width
        let minimum = max(Self.listMinimum, splitView.minPossiblePositionOfDivider(at: 0))
        let maximum = min(listItem.maximumThickness, splitView.maxPossiblePositionOfDivider(at: 0))
        guard width > 0, maximum >= minimum else { return nil }
        return min(max(width + CGFloat(direction * 12), minimum), maximum)
    }

    /// Whether the divider can move one keyboard step in this direction.
    package func canResizeList(by direction: Int) -> Bool {
        guard let width = keyboardListWidth(by: direction) else { return false }
        return abs(width - listItem.viewController.view.frame.width) > 0.5
    }

    /// Moves the same split divider a pointer drag uses.
    package func resizeList(by direction: Int) {
        guard let width = keyboardListWidth(by: direction), canResizeList(by: direction) else { return }
        if activityDetail == true {
            preferredActivityWidth = width
        } else if directMessagesLayout {
            directMessagesFollowsWindow = false
        } else {
            listFollowsWindow = false
        }
        splitView.setPosition(width, ofDividerAt: 0)
        layoutChanged()
    }

    /// Gives the shown list pane Slack's share of the window (`listWidth(forWindowWidth:)`) while it follows the window:
    /// the shell calls it after the split view's width changes, and the pane calls it as it comes back.
    package func fitListToWindow(layoutNow: Bool = true) {
        guard !exchangingRightCard, !listItem.isCollapsed else { return }
        if activityDetail == true {
            let available = splitView.bounds.width
            guard available >= Self.activitySplitMinimum else { return }
            let width = preferredActivityWidth ?? ((available - trailingGutter) / 2).rounded()
            positionList(at: min(max(width, listItem.minimumThickness), listItem.maximumThickness), layoutNow: layoutNow)
            return
        }
        let follows = directMessagesLayout ? directMessagesFollowsWindow : listFollowsWindow
        guard follows, activityDetail == nil, windowWidth > 0 else {
            return
        }
        if directMessagesLayout {
            listItem.maximumThickness = max(Self.listMaximum, windowWidth - FabricMetric.railWidth - Self.contentMinimum)
        }
        let width = directMessagesLayout ? Self.directMessagesWidth(forWindowWidth: windowWidth) : Self.listWidth(forWindowWidth: windowWidth)
        positionList(at: width, layoutNow: layoutNow)
    }

    /// Gives AppKit the final pane widths together. Moving each divider after changing the split frame would
    /// lay out the transcripts at several intermediate widths on each live resize event.
    package func prepareLivePaneWidths(in window: NSWindow?, splitWidth: CGFloat) -> Bool {
        guard let window, window.inLiveResize, !exchangingRightCard, windowWidth > 0 else {
            endLivePaneWidths()
            return false
        }
        let follows = directMessagesLayout ? directMessagesFollowsWindow : listFollowsWindow
        let listWidth: CGFloat?
        if listItem.isCollapsed {
            listWidth = nil
        } else if activityDetail == true {
            let width = preferredActivityWidth ?? ((splitWidth - trailingGutter) / 2).rounded()
            listWidth = min(max(width, listItem.minimumThickness), listItem.maximumThickness)
        } else if activityDetail == nil, follows {
            listWidth = directMessagesLayout ? Self.directMessagesWidth(forWindowWidth: windowWidth) : Self.listWidth(forWindowWidth: windowWidth)
        } else {
            listWidth = nil
        }
        if directMessagesLayout, activityDetail == nil {
            let maximum = max(Self.listMaximum, windowWidth - FabricMetric.railWidth - Self.contentMinimum)
            if listItem.maximumThickness != maximum { listItem.maximumThickness = maximum }
        }
        let rightWidth: CGFloat?
        if isRightCardShown, !rightCardStacked, !conversationItem.isCollapsed {
            let oldList = listItem.isCollapsed ? 0 : max(listItem.minimumThickness, listItem.viewController.view.frame.width)
            let preceding = leadingWidth() - oldList + (listWidth ?? oldList)
            let available = splitWidth - preceding - Self.contentMinimum - trailingGutter
            rightWidth = max(Self.rightCardMinimum, min(wantedRightCardWidth, available)) + trailingGutter
        } else {
            rightWidth = nil
        }
        liveListWidth = liveWidth(listWidth, of: listItem, keeping: liveListWidth, priority: .defaultHigh)
        liveRightWidth = liveWidth(rightWidth, of: rightCardItem, keeping: liveRightWidth, priority: .init(rawValue: 749))
        if liveResizeEnd == nil {
            liveResizeEnd = NotificationObservation(
                center: .default, names: [NSWindow.didEndLiveResizeNotification], object: window, delivery: .duringPost
            ) { [weak self] in self?.endLivePaneWidths() }
        }
        return true
    }

    private func liveWidth(
        _ width: CGFloat?, of item: NSSplitViewItem, keeping previous: NSLayoutConstraint?, priority: NSLayoutConstraint.Priority
    ) -> NSLayoutConstraint? {
        guard let width, let index = splitViewItems.firstIndex(where: { $0 === item }), splitView.arrangedSubviews.indices.contains(index) else {
            previous?.isActive = false
            return nil
        }
        let pane = splitView.arrangedSubviews[index]
        if let previous, unsafe previous.firstItem === pane {
            if previous.constant != width { previous.constant = width }
            return previous
        }
        previous?.isActive = false
        let constraint = pane.widthAnchor.constraint(equalToConstant: width)
        constraint.priority = priority
        constraint.isActive = true
        return constraint
    }

    private func endLivePaneWidths() {
        liveListWidth?.isActive = false
        liveRightWidth?.isActive = false
        liveListWidth = nil
        liveRightWidth = nil
        liveResizeEnd = nil
    }

    private func positionList(at width: CGFloat, layoutNow: Bool) {
        if layoutNow { splitView.layoutSubtreeIfNeeded() }
        guard abs(listItem.viewController.view.frame.width - width) >= 0.5 else {
            return
        }
        splitView.setPosition(width, ofDividerAt: 0)
        if layoutNow { splitView.layoutSubtreeIfNeeded() }
    }

    /// Fits the panes into a split view `width` wide, as the window narrows or widens (3.3.3), so no pane is ever
    /// squeezed below its minimum: narrowing first stacks an open right card in the conversation card's place, while the
    /// list pane, the conversation card and the right card no longer fit at 181, 400 and 320 pt, then collapses the list
    /// pane, while it and the conversation card's 400 pt no longer fit; widening brings the list pane back first, then
    /// the right card beside the conversation. Only what the window took away comes back. The shell calls it before it
    /// sizes the split view.
    package func fitPanes(width: CGFloat) {
        guard !exchangingRightCard, width > 0 else {
            return
        }
        if activityDetail != nil {
            fitActivity(width: width)
            return
        }
        let card = Self.rightCardMinimum + trailingGutter
        let content = Self.contentMinimum
        let list = Self.listMinimum
        if !rightCardItem.isCollapsed, !rightCardStacked, !rightCardFitsBesideConversation(in: width) {
            stackRightCard(true)
        }
        if !listItem.isCollapsed, width < list + content {
            keepFocusOutOfList()
            listCollapse = .narrowWindow
            listItem.isCollapsed = true
        }
        if listCollapse == .narrowWindow, width >= list + content + (rightCardItem.isCollapsed || rightCardStacked ? 0 : card) {
            listCollapse = .shown
            listItem.isCollapsed = false
        }
        if rightCardStacked, rightCardFitsBesideConversation(in: width) {
            stackRightCard(false)
        }
    }

    /// Focus in the conversation card as it is about to hide goes to the card taking its place: its first view that
    /// takes keyboard focus, or the window itself when it has none. AppKit would otherwise hand it to the next key view
    /// of the loop, the toolbar's search field, whose focus opens its suggestions over the card (A84, DESIGN.md 3.32.5).
    private func keepFocusOutOfConversation() {
        keepFocus(outOf: conversationItem.viewController.view, into: rightCardItem.viewController.view)
    }

    /// Focus in the list pane as it is about to hide goes to the window, not on to the search field and its suggestions.
    private func keepFocusOutOfList() {
        keepFocus(outOf: listItem.viewController.view, into: nil)
    }

    /// Focus inside `pane` goes to `next`'s first view that takes keyboard focus, or to the window itself.
    func keepFocus(outOf pane: NSView, into next: NSView?) {
        guard let window = FormKit.window(of: view), let focused = window.firstResponder as? NSView, focused.isDescendant(of: pane) else {
            return
        }
        window.makeFirstResponder(next.flatMap(Self.firstFocusable(in:)))
    }

    /// The first view under `root`, depth first, that is shown and takes keyboard focus.
    static func firstFocusable(in root: NSView) -> NSView? {
        if !root.isHiddenOrHasHiddenAncestor, root.acceptsFirstResponder, root.canBecomeKeyView {
            return root
        }
        for subview in root.subviews {
            if let found = firstFocusable(in: subview) {
                return found
            }
        }
        return nil
    }

    /// Puts the right card in the conversation card's place, filling it, or back beside the conversation card.
    private func stackRightCard(_ stacked: Bool) {
        guard stacked != rightCardStacked else {
            return
        }
        rightCardStacked = stacked
        rightCardStackChanged(stacked)
        if stacked {
            keepFocusOutOfConversation()
            // In the conversation card's place the card is held as the conversation card is: at least 400 pt, and the
            // pane that takes the window's extra width rather than the list pane.
            conversationItem.canCollapse = true
            conversationItem.isCollapsed = true
            rightCardItem.holdingPriority = conversationItem.holdingPriority
            applyRightCardLimits()
        } else {
            rightCardItem.holdingPriority = Self.rightCardHolding
            applyRightCardLimits()
            conversationItem.isCollapsed = false
            conversationItem.canCollapse = false
        }
    }

    /// Opens or closes the right card. In a window too narrow for both cards beside the list pane the right card takes
    /// the conversation card's place (`rightCardStacked`) and the list pane stays, as Slack's full-pane thread keeps its
    /// sidebar. Closing it brings the conversation card back. Either way the split is laid out at once, so the conversation takes its
    /// new width while the caller still knows which message it opened or closed a thread for (the conversation keeps
    /// that message where it was, the owner's report of 2026-11-17). Nothing slides or fades: Slack's Mac app opens and
    /// closes its side panel in one frame, so the first frame after the request shows every part in its final place
    /// (the owner's report of 2026-11-24).
    package func showRightCard(_ shown: Bool) {
        setRightCardShown(shown)
    }

    /// Commits the native divider while the caller still holds the anchor it opened or closed the card from.
    private func setRightCardShown(_ shown: Bool) {
        guard !exchangingRightCard, shown != isRightCardShown else {
            return
        }
        let place = { [self] in
            // While the card's item opens beside the conversation AppKit lays the shell out for the wider window it
            // asks for (724 pt in a 472 pt window). The window keeps its frame, so the split returns to its size from
            // before the exchange and the panes fit that width; fitted to the wider one, the list pane came back and the
            // card ran past the window's edge.
            let size = splitView.frame.size
            exchangingRightCard = true
            exchangeRightCard(shown)
            exchangingRightCard = false
            ShellWindow.holding(splitView)?.keepContentAtFrameSize()
            if splitView.frame.size != size {
                splitView.setFrameSize(size)
            }
            fitPanes(width: size.width)
            fitRightCardWidth()
            splitView.layoutSubtreeIfNeeded()
            itemsResized()
        }
        if let window = ShellWindow.holding(splitView) {
            window.keepingFrameDuringLayout(place)
        } else {
            place()
        }
    }

    /// Keeps at least one content pane visible without requiring the two cards' minimums at the same time.
    private func exchangeRightCard(_ shown: Bool) {
        if !shown {
            if rightCardStacked {
                conversationItem.minimumThickness = 0
                rightCardItem.minimumThickness = 0
                conversationItem.isCollapsed = false
            }
            rightCardItem.isCollapsed = true
            stackRightCard(false)
            conversationItem.minimumThickness = Self.contentMinimum
            return
        }
        let width = splitView.bounds.width
        let stacks = activityDetail == true || (width > 0 && !rightCardFitsBesideConversation(in: width))
        if stacks {
            conversationItem.minimumThickness = 0
            rightCardItem.minimumThickness = 0
        }
        rightCardItem.isCollapsed = false
        if stacks {
            stackRightCard(true)
            conversationItem.minimumThickness = Self.contentMinimum
        }
    }


    /// Whether the right card is open.
    package var isRightCardShown: Bool {
        !rightCardItem.isCollapsed
    }

    /// The feed fills the card until it has a source, then uses the sidebar position at sufficient width.
    package func showActivityLayout(detail: Bool) {
        guard activityDetail != detail else { return }
        if activityDetail == nil {
            previousListCollapse = listCollapse
            previousListWidth = listItem.viewController.view.frame.width
        }
        activityDetail = detail
        fitActivity(width: splitView.bounds.width)
        fitListToWindow(layoutNow: false)
    }

    /// Restores the destination's sidebar sizing as Activity leaves the split.
    package func hideActivityLayout(directMessages: Bool) {
        guard activityDetail != nil else { return }
        activityDetail = nil
        listItem.minimumThickness = Self.listMinimum
        let width: CGFloat?
        if directMessages != directMessagesLayout {
            width = selectSidebarMode(directMessages, leavingWidth: previousListWidth)
        } else {
            let follows = directMessagesLayout ? directMessagesFollowsWindow : listFollowsWindow
            width = follows ? nil : previousListWidth
        }
        restoreList(previousListCollapse ?? .shown)
        fitSidebar(restoring: width)
        previousListCollapse = nil
    }

    private func fitActivity(width: CGFloat) {
        let showsSplit = activityDetail == true && width >= Self.activitySplitMinimum && listCollapse != .search
        if showsSplit {
            listItem.minimumThickness = Self.activityFeedMinimum
            listItem.maximumThickness = min(Self.activityFeedMaximum, width - Self.contentMinimum - trailingGutter)
            listItem.isCollapsed = false
        } else {
            // Collapsing a focused sidebar lets AppKit select the next key view. Resign
            // it before both the full-width feed and a narrow detail hide the list.
            if !listItem.isCollapsed, listCollapse != .search { keepFocusOutOfList() }
            listItem.isCollapsed = true
        }
    }

    /// Search's results take the list pane's place (3.6.3): a shown pane is hidden until `restoreListAfterSearch()`; a
    /// pane already collapsed stays as it is.
    package func hideListForSearch() {
        guard !listItem.isCollapsed else {
            return
        }
        listCollapse = .search
        listItem.isCollapsed = true
    }

    /// Search closed: the list pane search hid comes back at its width. A pane the person showed or hid meanwhile
    /// stays as they left it.
    package func restoreListAfterSearch() {
        guard listCollapse == .search else {
            return
        }
        restoreList(.shown)
        fitListToWindow()
    }

    /// The window may have crossed the sidebar threshold while another page
    /// occupied its space. Restore the person's choice at the current width.
    private func restoreList(_ prior: ListPaneCollapse) {
        listCollapse = prior
        if activityDetail != nil {
            fitActivity(width: splitView.bounds.width)
            return
        }
        if prior == .shown || prior == .narrowWindow {
            listCollapse = splitView.bounds.width >= Self.listMinimum + Self.contentMinimum ? .shown : .narrowWindow
        }
        listItem.isCollapsed = listCollapse != .shown
    }

    /// Show Sidebar: the person collapses or shows the list pane.
    package func toggleListPane() {
        let collapse = !listItem.isCollapsed
        if collapse { keepFocusOutOfList() }
        if !collapse {
            // Only an explicit Show Sidebar can ask for more room. A sidebar
            // narrower than its minimum can lose every conversation name.
            let minimum = activityDetail == true ? Self.activitySplitMinimum : Self.listMinimum + Self.contentMinimum
            if splitView.bounds.width < minimum, let window = ShellWindow.holding(splitView) {
                guard !window.styleMask.contains(.fullScreen) else { return }
                var frame = window.frame
                frame.size.width += minimum - splitView.bounds.width
                if let area = window.screen?.visibleFrame {
                    guard area.width >= frame.width else { return }
                    frame.origin.x = max(area.minX, min(frame.minX, area.maxX - frame.width))
                }
                window.setFrame(frame, display: true)
            }
        }
        listCollapse = collapse ? .byPerson : .shown
        listItem.isCollapsed = collapse
        fitListToWindow()
    }
}
