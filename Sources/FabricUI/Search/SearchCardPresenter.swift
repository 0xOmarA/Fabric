package import AppKit
internal import FabricPresentation
internal import FabricStrings

/// How the results card and the conversation card share the content area (DESIGN.md 3.6.3, DIR §4.2 and §4.4), as
/// Slack's search shares it: the results take the list pane's place and fill the area beside the rail until a result is
/// opened, and its conversation then opens beside them (`search/021`, `search/035`).
nonisolated package enum SearchArrangement: Sendable, Hashable {
    /// The results card with the chosen conversation beside it.
    case beside
    /// No result chosen: the results card in place of the conversation card.
    case resultsOnly
    /// Below 980 pt with a result chosen: the conversation in place of the results; Back returns to them.
    case conversationOnly
}

/// The results card's width and the narrow-window stack (3.6.3).
nonisolated package enum SearchLayout {
    /// The window width below which the cards stack.
    package static let stackBelow: CGFloat = 980
    /// The narrowest the results card is.
    package static let minimumWidth: CGFloat = 400
    /// The widest the results card is.
    package static let maximumWidth: CGFloat = 600
    /// The share of the content area the results card's width formula leaves between the cards.
    package static let gap: CGFloat = 8

    /// The results card's width in a content area `width` wide: half of it, clamped to 400 to 600 pt (532 pt in a
    /// 1440 pt window, whose content area is 1108 pt).
    package static func cardWidth(contentArea width: CGFloat) -> CGFloat {
        min(max(((width - 3 * gap) / 2 - 10).rounded(), minimumWidth), maximumWidth)
    }

    /// How the cards share a window `width` wide, with or without a chosen result: the results alone until one is chosen;
    /// then its conversation beside them, or in their place below 980 pt.
    package static func arrangement(windowWidth width: CGFloat, chosen: Bool) -> SearchArrangement {
        guard chosen else {
            return .resultsOnly
        }
        return width < stackBelow ? .conversationOnly : .beside
    }
}

/// Puts the results card into the window's split view, between the list pane and the conversation card, and takes it
/// out again (3.6.3): the results take the list pane's place, as current Slack's replace its sidebar, so the pane is
/// hidden while they are open and comes back as it was; the thread card and the profile panel close while the results
/// are open and come back as they were when search closes. Below 980 pt the results card replaces the conversation
/// card, and a chosen result replaces the results. The card's width follows the content area: the window's owner calls `followLayout()` from the split
/// view's one layout hook, so a resize, a list pane collapsing or expanding, or crossing 980 pt arranges the cards
/// again. The presenter never wraps that hook itself: a window builds a presenter per account shown.
///
/// ```swift
/// let presenter = SearchCardPresenter(split: shell.split, results: results, options: shell.options)
/// presenter.open(windowWidth: window.frame.width)
/// presenter.chose(true, windowWidth: window.frame.width)
/// presenter.close()
/// ```
package final class SearchCardPresenter {
    /// The split view.
    private let split: MainSplitViewController
    /// The card holding the results.
    package let host: SearchResultsCardHost
    /// The results card's split item.
    package let item: NSSplitViewItem
    /// Whether the right card was open when search opened.
    private var rightCardWasShown = false
    /// Whether the results card is in the split view.
    package private(set) var isOpen = false
    /// The arrangement applied last.
    package private(set) var arrangement = SearchArrangement.beside
    /// Whether a result is chosen.
    package private(set) var chosen = false
    /// Whether the close circle closed the card beside the results, which widened to the content area (3.6.5); choosing
    /// a result shows the card again.
    package private(set) var besideClosed = false
    /// The results card's width applied last, its leading inset included.
    package private(set) var appliedWidth: CGFloat = 0
    /// Told after each arrangement and close, so the card beside the results shows its close circle exactly while it
    /// is beside them.
    package var arranged: () -> Void = {}

    /// A presenter of `results` in `split`.
    package init(split: MainSplitViewController, results: SearchResultsViewController, options: DisplayOptionsSource) {
        self.split = split
        host = SearchResultsCardHost(content: results, options: options)
        item = NSSplitViewItem(viewController: host)
        item.canCollapse = true
        item.titlebarSeparatorStyle = .none
        item.holdingPriority = NSLayoutConstraint.Priority(260)
    }

    /// Follows the split view's layout: crossing 980 pt stacks or unstacks the cards, and a change of the content
    /// area's width (a window resize, the list pane collapsing or expanding) gives the results card its new width. The
    /// change waits for the next layout pass instead of laying out inside this one.
    package func followLayout() {
        let width = split.windowWidth
        guard isOpen, width > 0 else {
            return
        }
        let arrangement = currentArrangement(windowWidth: width)
        let layout = ShellRootController.layout(width: width, fullScreen: false)
        let resized = arrangement == .beside && abs(cardWidth(for: layout) - appliedWidth) >= 0.5
        guard arrangement != self.arrangement || layout != host.layout || resized else {
            return
        }
        arrange(windowWidth: width, now: false)
    }

    /// The results card's width in the content area now, with its leading inset.
    private func cardWidth(for layout: CardLayout) -> CGFloat {
        let listWidth = split.listItem.isCollapsed ? 0 : split.listItem.viewController.view.frame.width
        let content = max(split.splitView.bounds.width - listWidth, 0)
        return SearchLayout.cardWidth(contentArea: content) + SearchResultsCardHost.leadingInset
    }

    /// Opens the results card in a window `width` wide.
    package func open(windowWidth width: CGFloat) {
        guard !isOpen else {
            arrange(windowWidth: width)
            return
        }
        isOpen = true
        chosen = false
        besideClosed = false
        rightCardWasShown = split.isRightCardShown
        if rightCardWasShown {
            split.showRightCard(false)
        }
        split.hideListForSearch()
        split.insertSplitViewItem(item, at: 1)
        arrange(windowWidth: width)
    }

    /// Closes the results card; the conversation card and the right card come back as they were.
    package func close() {
        guard isOpen else {
            return
        }
        isOpen = false
        chosen = false
        besideClosed = false
        split.conversationItem.isCollapsed = false
        split.conversationItem.canCollapse = false
        split.removeSplitViewItem(item)
        split.restoreListAfterSearch()
        if rightCardWasShown {
            split.showRightCard(true)
        }
        arranged()
    }

    /// A result was chosen (or the choice cleared) in a window `width` wide: a chosen result shows the card beside the
    /// results again after the close circle closed it.
    package func chose(_ chosen: Bool, windowWidth width: CGFloat) {
        self.chosen = chosen
        if chosen {
            besideClosed = false
        }
        arrange(windowWidth: width)
    }

    /// The close circle of the card beside the results (3.6.5): that card closes and the results card widens to the
    /// content area, in a window `width` wide.
    package func closeBeside(windowWidth width: CGFloat) {
        guard isOpen, arrangement == .beside else {
            return
        }
        besideClosed = true
        chosen = false
        arrange(windowWidth: width)
    }

    /// How the cards share a window `width` wide now: the results alone once the card beside them was closed; the
    /// chosen conversation in their place while the list pane the person showed leaves too little room for the results
    /// card and the conversation card at their minimums, since the list pane is never squeezed below its own (3.3.3).
    private func currentArrangement(windowWidth width: CGFloat) -> SearchArrangement {
        let arrangement = SearchLayout.arrangement(windowWidth: width, chosen: chosen)
        if arrangement == .beside, !split.listItem.isCollapsed {
            let content = split.splitView.bounds.width - max(split.listItem.viewController.view.frame.width, MainSplitViewController.listMinimum)
            if content < SearchLayout.minimumWidth + MainSplitViewController.contentMinimum {
                return besideClosed ? .resultsOnly : .conversationOnly
            }
        }
        return besideClosed && arrangement == .beside ? .resultsOnly : arrangement
    }

    /// Applies the arrangement and the card's width for a window `width` wide, laying the split view out `now` unless a
    /// layout pass is running.
    package func arrange(windowWidth width: CGFloat, now: Bool = true) {
        guard isOpen else {
            return
        }
        let arrangement = currentArrangement(windowWidth: width)
        self.arrangement = arrangement
        host.layout = ShellRootController.layout(width: width, fullScreen: false)
        host.followsList = !split.listItem.isCollapsed
        let gutter = host.layout == .edgeToEdge ? 0 : FabricMetric[.cardGutter]
        let listWidth = split.listItem.isCollapsed ? 0 : split.listItem.viewController.view.frame.width
        let cardWidth = cardWidth(for: host.layout)
        switch arrangement {
        case .beside:
            split.conversationItem.isCollapsed = false
            item.isCollapsed = false
            item.minimumThickness = cardWidth
            item.maximumThickness = cardWidth
            appliedWidth = cardWidth
            host.trailingInset = 0
            host.isTrailing = false
        case .resultsOnly:
            appliedWidth = 0
            split.conversationItem.canCollapse = true
            split.conversationItem.isCollapsed = true
            item.isCollapsed = false
            item.minimumThickness = SearchLayout.minimumWidth
            item.maximumThickness = NSSplitViewItem.unspecifiedDimension
            host.trailingInset = gutter
            host.isTrailing = true
        case .conversationOnly:
            appliedWidth = 0
            split.conversationItem.isCollapsed = false
            item.isCollapsed = true
        }
        defer { arranged() }
        guard now else {
            split.splitView.needsLayout = true
            return
        }
        split.splitView.layoutSubtreeIfNeeded()
        if arrangement == .beside {
            // Bringing the conversation card back may take its room from the list pane; the list keeps the width it had.
            if !split.listItem.isCollapsed {
                split.splitView.setPosition(listWidth, ofDividerAt: 0)
            }
            split.splitView.setPosition(listWidth + cardWidth, ofDividerAt: 1)
        }
    }
}

/// The split item's controller of the results card: a floating card (C30) holding the results, meeting what is before it
/// as the conversation card does (`cardSharedInset`): the rail while the results hold the list pane's place, the list
/// pane when the person shows it beside them. Its trailing side meets the conversation card beside it, or stops
/// `cardGutter` before the window's edge as the last card.
package final class SearchResultsCardHost: NSViewController {
    /// The card's inset from the item's leading edge, the conversation card's.
    package static let leadingInset = FabricMetric[.cardSharedInset]
    /// The card.
    package let card: FloatingCardView
    /// The results.
    package let content: SearchResultsViewController
    /// What the card shows: `content`, or the new results page once `show(_:)` put it there.
    package private(set) var shown: NSViewController
    /// The card's inset from the item's trailing edge: none beside the conversation card, `cardGutter` when it is the
    /// last card.
    package var trailingInset: CGFloat = 0 {
        didSet { viewIfLoaded?.needsLayout = true }
    }
    /// Whether the card is the last of the split, meeting the window's trailing edge.
    package var isTrailing = false {
        didSet { viewIfLoaded?.needsLayout = true }
    }
    /// Whether the list pane shows before the card; when it does not, the card is the leading pane after the rail.
    package var followsList = false {
        didSet { viewIfLoaded?.needsLayout = true }
    }
    /// The shell's layout: floating cards keep 8 pt of field on their leading side; edge to edge they meet the list pane.
    package var layout = CardLayout.floating {
        didSet { viewIfLoaded?.needsLayout = true }
    }

    /// A card holding `content`.
    package init(content: SearchResultsViewController, options: DisplayOptionsSource) {
        self.content = content
        shown = content
        card = FloatingCardView(options: options)
        card.identifier = SearchIdentifier.resultsCardSurface
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// A clear container holding the card, and the results in the card's surface.
    override package func loadView() {
        let container = FlippedClearView(frame: CGRect(x: 0, y: 0, width: 540, height: 600))
        container.addSubview(card)
        addChild(shown)
        shown.view.frame = card.contentView.bounds
        shown.view.autoresizingMask = [.width, .height]
        card.contentView.addSubview(shown.view)
        view = container
    }

    /// Shows `controller` in the card in place of what it showed (the new results page, DESIGN.md 3.6.3).
    package func show(_ controller: NSViewController) {
        guard controller !== shown else {
            return
        }
        if isViewLoaded {
            shown.view.removeFromSuperview()
        }
        shown.removeFromParent()
        shown = controller
        guard isViewLoaded else {
            return
        }
        addChild(controller)
        controller.view.frame = card.contentView.bounds
        controller.view.autoresizingMask = [.width, .height]
        card.contentView.addSubview(controller.view)
    }

    /// Insets the card.
    override package func viewDidLayout() {
        super.viewDidLayout()
        let bounds = view.bounds
        let leading = Self.leadingInset
        card.frame = CGRect(x: leading, y: 0, width: max(bounds.width - leading - trailingInset, 0), height: bounds.height)
        card.placement = CardPlacement(layout: layout, isLeadingPane: !followsList, isTrailingPane: isTrailing, follows: followsList ? .listPane : .field)
        shown.view.frame = card.contentView.bounds
    }
}

/// The 28 pt glass close circle of the card beside the results (DESIGN.md 3.6.5, 2.9.2's "Search preview close"), after its
/// header's actions capsule: `xmark` 12.5 pt semibold on a system glass circle (`bezelStyle = .glass`,
/// `borderShape = .circle`, `controlSize = .large`), which draws its own hover and press. It closes that card, and the
/// results card widens to the content area.
package final class SearchBesideCloseView: NSView {
    /// The circle's side.
    package static let side: CGFloat = 28
    /// The gap between the actions capsule and the circle.
    package static let gap: CGFloat = 8
    /// The button: a window button (`KeyStopButton`), so it shows the pointing hand, and, as AppKit's buttons do, it acts
    /// on the first click into a window that is not the active one (a header button, the lead's list of 2026-11-13).
    package let button = KeyStopButton()
    /// What the button does.
    package var onClose: () -> Void = {}

    /// A close circle.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: Self.side, height: Self.side))
        button.bezelStyle = .glass
        button.borderShape = .circle
        button.controlSize = .large
        button.image = FabricSymbol.image(SymbolUse(.xmark, 12.5, .semibold))
        button.imagePosition = .imageOnly
        button.title = ""
        button.toolTip = L10n.searchCloseConversation()
        button.setVoiceOverLabel(L10n.searchCloseConversation())
        button.target = self
        button.action = #selector(closeClicked(_:))
        addSubview(button)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The circle fills the view; the glyph follows the appearance.
    override package func layout() {
        super.layout()
        button.frame = bounds
        button.contentTintColor = FabricColor.resolved(.bodyText, in: DesignAppearance(effectiveAppearance)).color
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    /// The button closes the card.
    @objc private func closeClicked(_ sender: Any?) {
        onClose()
    }
}
