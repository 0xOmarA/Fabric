package import AppKit
internal import FabricPresentation

/// How the results card and the conversation card share the content area (DESIGN.md 3.6.3, DIR §4.2 and §4.4).
nonisolated package enum SearchArrangement: Sendable, Hashable {
    /// The results card with the chosen conversation beside it.
    case beside
    /// Below 980 pt with no result chosen: the results card in place of the conversation card.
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
    /// The field between the results card and the conversation card.
    package static let gap: CGFloat = 8

    /// The results card's width in a content area `width` wide: half of it, clamped to 400 to 600 pt (532 pt in a
    /// 1440 pt window, whose content area is 1108 pt).
    package static func cardWidth(contentArea width: CGFloat) -> CGFloat {
        min(max(((width - 3 * gap) / 2 - 10).rounded(), minimumWidth), maximumWidth)
    }

    /// How the cards share a window `width` wide, with or without a chosen result.
    package static func arrangement(windowWidth width: CGFloat, chosen: Bool) -> SearchArrangement {
        guard width < stackBelow else {
            return .beside
        }
        return chosen ? .conversationOnly : .resultsOnly
    }
}

/// Puts the results card into the window's split view, between the list pane and the conversation card, and takes it
/// out again (3.6.3): the thread card and the profile panel close while the results are open and come back as they were
/// when search closes. Below 980 pt the results card replaces the conversation card, and a chosen result replaces the
/// results.
///
/// ```swift
/// let presenter = SearchCardPresenter(split: shell.split, results: results, options: .shared)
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

    /// A presenter of `results` in `split`.
    package init(split: MainSplitViewController, results: SearchResultsViewController, options: DisplayOptionsSource) {
        self.split = split
        host = SearchResultsCardHost(content: results, options: options)
        item = NSSplitViewItem(viewController: host)
        item.canCollapse = true
        item.titlebarSeparatorStyle = .none
        item.holdingPriority = NSLayoutConstraint.Priority(260)
        let placeCards = split.layoutChanged
        split.layoutChanged = { [weak self] in
            placeCards()
            self?.followWindowWidth()
        }
    }

    /// Follows the window's width at each layout of the split view: crossing 980 pt stacks or unstacks the cards. The
    /// change waits for the next layout pass instead of laying out inside this one.
    private func followWindowWidth() {
        let width = split.windowWidth
        guard isOpen, width > 0,
            SearchLayout.arrangement(windowWidth: width, chosen: chosen) != arrangement
                || ShellRootController.layout(width: width, fullScreen: false) != host.layout
        else {
            return
        }
        arrange(windowWidth: width, now: false)
    }

    /// Opens the results card in a window `width` wide.
    package func open(windowWidth width: CGFloat) {
        guard !isOpen else {
            arrange(windowWidth: width)
            return
        }
        isOpen = true
        chosen = false
        rightCardWasShown = split.isRightCardShown
        if rightCardWasShown {
            split.showRightCard(false)
        }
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
        split.conversationItem.isCollapsed = false
        split.conversationItem.canCollapse = false
        split.removeSplitViewItem(item)
        if rightCardWasShown {
            split.showRightCard(true)
        }
    }

    /// A result was chosen (or the choice cleared) in a window `width` wide.
    package func chose(_ chosen: Bool, windowWidth width: CGFloat) {
        self.chosen = chosen
        arrange(windowWidth: width)
    }

    /// Applies the arrangement and the card's width for a window `width` wide, laying the split view out `now` unless a
    /// layout pass is running.
    package func arrange(windowWidth width: CGFloat, now: Bool = true) {
        guard isOpen else {
            return
        }
        let arrangement = SearchLayout.arrangement(windowWidth: width, chosen: chosen)
        self.arrangement = arrangement
        host.layout = ShellRootController.layout(width: width, fullScreen: false)
        let gap = host.layout == .edgeToEdge ? 0 : SearchLayout.gap
        let listWidth = split.listItem.isCollapsed ? 0 : split.listItem.viewController.view.frame.width
        let content = max(split.splitView.bounds.width - listWidth, 0)
        let cardWidth = SearchLayout.cardWidth(contentArea: content) + gap
        switch arrangement {
        case .beside:
            split.conversationItem.isCollapsed = false
            item.isCollapsed = false
            item.minimumThickness = cardWidth
            item.maximumThickness = cardWidth
            host.trailingInset = 0
        case .resultsOnly:
            split.conversationItem.canCollapse = true
            split.conversationItem.isCollapsed = true
            item.isCollapsed = false
            item.minimumThickness = SearchLayout.minimumWidth
            item.maximumThickness = NSSplitViewItem.unspecifiedDimension
            host.trailingInset = gap
        case .conversationOnly:
            split.conversationItem.isCollapsed = false
            item.isCollapsed = true
        }
        guard now else {
            split.splitView.needsLayout = true
            return
        }
        split.splitView.layoutSubtreeIfNeeded()
        if arrangement == .beside {
            split.splitView.setPosition(listWidth + cardWidth, ofDividerAt: 1)
        }
    }
}

/// The split item's controller of the results card: a floating card (C30) holding the results, 8 pt of field on its
/// leading side; its trailing side meets the conversation card's own 8 pt inset.
package final class SearchResultsCardHost: NSViewController {
    /// The card.
    package let card: FloatingCardView
    /// The results.
    package let content: SearchResultsViewController
    /// The card's inset from the item's trailing edge: none beside the conversation card, 8 pt when it is the last card.
    package var trailingInset: CGFloat = 0 {
        didSet { viewIfLoaded?.needsLayout = true }
    }
    /// The shell's layout: floating cards keep 8 pt of field on their leading side; edge to edge they meet the list pane.
    package var layout = CardLayout.floating {
        didSet { viewIfLoaded?.needsLayout = true }
    }

    /// A card holding `content`.
    package init(content: SearchResultsViewController, options: DisplayOptionsSource) {
        self.content = content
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
        addChild(content)
        content.view.frame = card.contentView.bounds
        content.view.autoresizingMask = [.width, .height]
        card.contentView.addSubview(content.view)
        view = container
    }

    /// Insets the card.
    override package func viewDidLayout() {
        super.viewDidLayout()
        let bounds = view.bounds
        let leading = layout == .edgeToEdge ? 0 : SearchLayout.gap
        card.frame = CGRect(x: leading, y: 0, width: max(bounds.width - leading - trailingInset, 0), height: bounds.height)
        card.placement = CardPlacement(layout: layout, isLeadingPane: false, isTrailingPane: trailingInset > 0 || layout == .edgeToEdge, follows: .listPane)
        content.view.frame = card.contentView.bounds
    }
}
