package import AppKit
internal import FabricComponents

/// The main window's content view controller (DESIGN.md 3.3.1, 3.3.3, C30): its view is the field, the window's root,
/// holding the rail, 72 pt along the window's leading edge below the band, and the split view from the rail to the
/// trailing edge; while the account has spaces, Slack's workspace switcher too, the 64 pt space column along the leading
/// edge, with the rail and the split view moved inward by it. The list pane and the cards sit in the split view; the
/// field shows in the band, the rail, the gutters and the corners outside the rounded list pane. In a right-to-left
/// language the shell mirrors as the band over it does: the space column and the rail run along the window's right
/// edge, the split view (which lays its items out from its right edge) fills the rest, the field's glows mirror, and the
/// conversation starts `conversationLeading` from the window's right edge, where the band starts its search field.
///
/// Above the narrow width the list pane and the cards are one container, as Slack's sidebar, conversation and thread
/// are: they meet one another with no field between them, and the container stops `cardGutter` (4 pt) of field before
/// the window's trailing and bottom edges, its outer corners in `cardRadius`. Below 980 pt, or when
/// `ShellLayout.floatingAllowed` is false, the shell goes edge to edge (2.9.12): the container meets the window's edges,
/// with the corners 2.4 gives that layout. In full screen the inset stays and the corners are fixed.
///
/// ```swift
/// let shell = ShellRootController(list: sidebar, conversation: conversation, right: inspector, options: .shared)
/// window.contentViewController = shell
/// ```
package final class ShellRootController: NSViewController {
    /// The display options the field and the cards follow.
    package let options: DisplayOptionsSource
    /// The state the field and the list pane's wash draw in.
    package let fieldState: FieldState
    /// The field, the window's root view.
    package let field: FieldView
    /// The rail.
    package let rail = RailView()
    /// The list pane.
    package let listPane: ListPaneController
    /// The conversation card.
    package let conversationCard: CardHostController
    /// The right card.
    package let rightCard: CardHostController
    /// The split view of the list pane and the two cards.
    package let split: MainSplitViewController
    /// The layout applied last.
    package private(set) var layout = CardLayout.floating
    /// The presentation of the split's trailing divider.
    private let rightCardTransition = RightCardTransition()
    /// Called with the window x at which the conversation starts, and the window's width, whenever the list pane or the
    /// layout changes, so the toolbar's search field starts there and takes its share, as Slack's does.
    package var contentLeadingChanged: (_ leading: CGFloat, _ windowWidth: CGFloat) -> Void = { _, _ in }
    /// Moves the divider between the list pane and conversation.
    private let listWidthTransition = ListWidthTransition()
    /// The docked call bar along the window's foot, under the rail, the list pane and the cards, while a call's window
    /// is hidden (DESIGN.md 3.25.2, Slack's docked huddle bar): the rail and the split view stop above it.
    package var dockBar: NSView? {
        didSet {
            guard dockBar !== oldValue else {
                return
            }
            oldValue?.removeFromSuperview()
            dockBar.map(field.addSubview)
            field.needsLayout = true
            viewIfLoaded?.needsLayout = true
        }
    }
    /// The docked bar's height (2.5 `callCapsule`).
    package static let dockBarHeight: CGFloat = FabricMetric[.callCapsule]
    /// The banner along the bottom of the list pane and the cards (DESIGN.md 3.20.2, Slack's permission banner,
    /// `states/038`): the split view stops above it, and it runs from the list pane's leading edge to the window's
    /// trailing gutter with `cardGutter` of field above and below it (none edge to edge), above the docked call bar.
    package var footBanner: NSView? {
        didSet {
            guard footBanner !== oldValue else {
                return
            }
            oldValue?.removeFromSuperview()
            footBanner.map(field.addSubview)
            field.needsLayout = true
            viewIfLoaded?.needsLayout = true
        }
    }
    /// The foot banner's height.
    package static var footBannerHeight: CGFloat {
        NotificationsBannerView.height
    }
    /// Whether the window is in full screen, which the window controller sets from the window's notifications.
    package var isFullScreen = false {
        didSet {
            guard isFullScreen != oldValue else {
                return
            }
            viewIfLoaded?.needsLayout = true
        }
    }

    /// The shell over `list` (the list pane's content), `conversation` and `right` (the two cards' contents).
    package init(list: NSViewController, conversation: NSViewController, right: NSViewController, options: DisplayOptionsSource) {
        self.options = options
        fieldState = FieldState(options: options)
        field = FieldView(state: fieldState, frame: CGRect(x: 0, y: 0, width: 1_280, height: 800))
        field.identifier = ShellIdentifier.field
        listPane = ListPaneController(content: list, state: fieldState, field: field)
        conversationCard = CardHostController(content: conversation, options: options, identifier: ShellIdentifier.conversationCard)
        rightCard = CardHostController(content: right, options: options, identifier: ShellIdentifier.rightCard)
        split = MainSplitViewController(list: listPane, conversation: conversationCard, right: rightCard)
        super.init(nibName: nil, bundle: nil)
        split.listWidthPresentation = { [weak self] apply in
            guard let self else {
                apply()
                return
            }
            self.listWidthTransition.perform(
                reduced: self.options.options.motion == .reduced, duration: MotionToken.standard.seconds, host: self.field,
                list: self.listPane.view, conversation: self.conversationCard.card, conversationFill: self.conversationCard.card.contentView,
                apply: apply)
        }
        rail.attach(field: field, options: options)
        split.layoutChanged = { [weak self] in
            self?.placeCards()
        }
        split.rightCardPresentation = { [weak self] opening, animated, apply in
            guard let self else {
                apply()
                return
            }
            self.presentRightCard(opening: opening, animated: animated, apply: apply)
        }
    }

    /// Removes transient conversation pictures before a room or account changes.
    package func cancelRightCardTransition() {
        rightCardTransition.cancel()
    }

    /// Presents the two widths around the live divider while the transcript keeps its reading position.
    private func presentRightCard(opening: Bool, animated: Bool, apply: () -> Void) {
        guard animated else {
            cancelRightCardTransition()
            apply()
            return
        }
        let reduced = options.options.motion == .reduced
        rightCardTransition.perform(
            opening: opening, reduced: reduced, duration: reduced ? MotionToken.quick.seconds : MotionToken.standard.seconds,
            rightToLeft: field.userInterfaceLayoutDirection == .rightToLeft, gutter: split.trailingGutter, split: split.view, host: field,
            conversation: conversationCard.card, conversationFill: conversationCard.card.contentView, side: rightCard.card,
            stackedWhenOpen: { self.split.rightCardStacked }, apply: apply)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The field with the rail and the split view in it.
    override package func loadView() {
        field.autoresizingMask = [.width, .height]
        field.addSubview(rail)
        addChild(split)
        field.addSubview(split.view)
        view = field
    }

    /// Places the rail along the window's leading edge and the split view after it, then the cards.
    override package func viewDidLayout() {
        super.viewDidLayout()
        let bounds = field.bounds
        let band = FabricMetric[.toolbarBand]
        let railWidth = FabricMetric[.railWidth]
        let rightToLeft = field.userInterfaceLayoutDirection == .rightToLeft
        layout = Self.layout(width: bounds.width, fullScreen: isFullScreen)
        split.windowWidth = bounds.width
        fieldState.direction = rightToLeft ? .rightToLeft : .leftToRight
        let gutter = layout == .edgeToEdge ? 0 : FabricMetric[.cardGutter]
        let bar = dockBar == nil ? 0 : Self.dockBarHeight
        let banner = footBanner == nil ? 0 : Self.footBannerHeight + gutter
        // One column: the rail holds the spaces under its tabs, and nothing lies before it (the owner's word, 2026-11-13).
        rail.frame = CGRect(x: rightToLeft ? bounds.width - railWidth : 0, y: band, width: railWidth, height: max(bounds.height - band - bar, 0))
        let splitWidth = max(bounds.width - railWidth, 0)
        let widthChanged = split.view.frame.width != splitWidth || split.trailingGutter != gutter
        split.trailingGutter = gutter
        split.fitPanes(width: splitWidth)
        split.view.frame = CGRect(
            x: rightToLeft ? 0 : railWidth, y: band, width: splitWidth, height: max(bounds.height - band - gutter - bar - banner, 0))
        if widthChanged {
            split.fitRightCardWidth()
        }
        footBanner?.frame = CGRect(
            x: rightToLeft ? gutter : railWidth, y: bounds.height - bar - gutter - Self.footBannerHeight, width: max(splitWidth - gutter, 0),
            height: Self.footBannerHeight)
        dockBar?.frame = CGRect(x: 0, y: bounds.height - bar, width: bounds.width, height: bar)
        placeCards()
    }

    /// The layout at a window `width`: full screen keeps the gutters with fixed corners; otherwise 2.9.12's rule.
    package static func layout(width: CGFloat, fullScreen: Bool) -> CardLayout {
        if fullScreen {
            return .fullScreen
        }
        return FabricMetric.isFloating(windowWidth: width, floatingAllowed: ShellLayout.floatingAllowed) ? .floating : .edgeToEdge
    }

    /// Gives each card its insets and placement, and the list pane its corners, for the layout and what is open: the
    /// cards meet the list pane and each other (`cardSharedInset`), and the trailing card stops `cardGutter` before the
    /// window's trailing edge above the narrow width.
    private func placeCards() {
        let floating = layout != .edgeToEdge
        let gutter = floating ? FabricMetric[.cardGutter] : 0
        let shared = FabricMetric[.cardSharedInset]
        let rightShown = split.isRightCardShown
        let listShown = !split.listItem.isCollapsed
        // A card the split holds between the list pane and the conversation (search's results) comes before it.
        let afterCard = split.splitViewItems.prefix { $0 !== split.conversationItem }.dropFirst().contains { !$0.isCollapsed }
        listPane.corners = floating ? .floating : .edgeToEdge
        conversationCard.insets = CardInsets(leading: shared, trailing: rightShown ? shared : gutter)
        conversationCard.card.placement = CardPlacement(
            layout: layout, isLeadingPane: !listShown && !afterCard, isTrailingPane: !rightShown, follows: afterCard ? .card : listShown ? .listPane : .field)
        rightCard.insets = CardInsets(leading: shared, trailing: gutter)
        // Stacked in the conversation card's place (a window too narrow for both), the right card follows what the
        // conversation card followed.
        let stacked = split.rightCardStacked
        rightCard.card.placement = CardPlacement(
            layout: layout, isLeadingPane: stacked && !listShown, isTrailingPane: true, follows: stacked ? (listShown ? .listPane : .field) : .card)
        contentLeadingChanged(conversationLeading, field.bounds.width)
    }

    /// How far from the window's leading edge the conversation card starts: after the list pane, or after the rail
    /// while the list pane is collapsed. It is a window x in a left-to-right language, and measured from the window's
    /// right edge in a right-to-left one, as the band measures it.
    /// While search's results hold the list pane's place it is where the conversation started before, so the toolbar's
    /// field, which starts there, stays under the query being typed.
    package var conversationLeading: CGFloat {
        let list: CGFloat =
            switch split.listCollapse {
            case .search: split.listWidthBeforeSearch
            case .shown, .automatic, .byPerson, .narrowWindow: split.listItem.isCollapsed ? 0 : listPane.view.frame.width
            }
        return FabricMetric[.railWidth] + list + FabricMetric[.cardSharedInset]
    }
}

/// How far a card insets itself from its split item's leading and trailing edges (3.3.3); the top meets the band and
/// the bottom the split view's own bottom, which stops above the window's bottom gutter.
nonisolated package struct CardInsets: Sendable, Hashable {
    /// From the leading edge.
    package let leading: CGFloat
    /// From the trailing edge.
    package let trailing: CGFloat

    /// Insets of `leading` and `trailing`.
    package init(leading: CGFloat, trailing: CGFloat) {
        self.leading = leading
        self.trailing = trailing
    }
}

/// A split item's controller that draws one floating card (C30) and puts its content controller's view in the card's
/// surface. The space around the card is clear, so the field shows in the gutters.
package final class CardHostController: NSViewController {
    /// The card.
    package let card: FloatingCardView
    /// The card's content.
    package let content: NSViewController
    /// The card's insets inside the item.
    package var insets = CardInsets(leading: 8, trailing: 8) {
        didSet {
            guard insets != oldValue, isViewLoaded else {
                return
            }
            placeCard()
        }
    }

    /// A card holding `content`, following `options`, whose surface names itself with `identifier`.
    package init(content: NSViewController, options: DisplayOptionsSource, identifier: NSUserInterfaceItemIdentifier) {
        self.content = content
        card = FloatingCardView(options: options)
        card.identifier = identifier
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// A clear container holding the card, and the content in the card's surface.
    override package func loadView() {
        let container = FlippedClearView(frame: CGRect(x: 0, y: 0, width: 600, height: 600))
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
        placeCard()
    }

    /// Frames the card by the insets at once, so a change of what is open never waits for another layout pass. The
    /// leading inset is on the right in a right-to-left language, where the split view lays its items out mirrored.
    private func placeCard() {
        let bounds = view.bounds
        let left = view.userInterfaceLayoutDirection == .rightToLeft ? insets.trailing : insets.leading
        card.frame = CGRect(x: left, y: 0, width: max(bounds.width - insets.leading - insets.trailing, 0), height: bounds.height)
        content.view.frame = card.contentView.bounds
    }
}

/// The list pane's split item controller (2.9.5): its view is the wash, filling the item, with the list pane's content
/// over it, clipped to the pane's rounded shape so a row's fill (the selected row's grey) never draws over the field
/// in the pane's corners.
package final class ListPaneController: NSViewController {
    /// The content: the account's list, a form or a status line.
    package let content: NSViewController
    /// The wash.
    package let wash: ListWashView
    /// The content's clip, in the pane's corner shape.
    package let clip = PaneClipView()
    /// The pane's corners: floating or edge to edge.
    package var corners: PaneCorners {
        get { wash.corners }
        set {
            wash.corners = newValue
            clip.corners = newValue
        }
    }

    /// A pane holding `content` over the wash of `state` on `field`.
    package init(content: NSViewController, state: FieldState, field: FieldView) {
        self.content = content
        wash = ListWashView(state: state, field: field, frame: CGRect(x: 0, y: 0, width: MainSplitViewController.listWidth, height: 600))
        wash.identifier = ShellIdentifier.listPane
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The wash with the clipped content over it.
    override package func loadView() {
        addChild(content)
        clip.frame = wash.bounds
        clip.autoresizingMask = [.width, .height]
        wash.addSubview(clip)
        content.view.frame = clip.bounds
        content.view.autoresizingMask = [.width, .height]
        clip.addSubview(content.view)
        view = wash
    }

    /// The clip and the content fill the pane.
    override package func viewDidLayout() {
        super.viewDidLayout()
        clip.frame = wash.bounds
        content.view.frame = clip.bounds
    }
}

/// A view that clips its subviews to the list pane's corners (2.4): the two leading corners in Slack's container, the
/// top leading corner only edge to edge, the circular corners `PaneCorners.path(in:leftToRight:)` draws the wash in.
package final class PaneClipView: NSView {
    /// The corners clipped.
    package var corners = PaneCorners.floating {
        didSet { applyCorners() }
    }

    /// A clipping view.
    override package init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.cornerCurve = .circular
        applyCorners()
    }

    /// Clips are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The leading corners change sides with the direction.
    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { applyCorners() }
    }

    /// The layer's corner radius and the corners it rounds (the layer's y runs up, so the top is `maxY`).
    private func applyCorners() {
        layer?.cornerRadius = FabricMetric[.cardRadius]
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        let leadingTop: CACornerMask = rightToLeft ? .layerMaxXMaxYCorner : .layerMinXMaxYCorner
        let leadingBottom: CACornerMask = rightToLeft ? .layerMaxXMinYCorner : .layerMinXMinYCorner
        switch corners {
        case .floating: layer?.maskedCorners = [leadingTop, leadingBottom]
        case .edgeToEdge: layer?.maskedCorners = leadingTop
        }
    }
}

/// A clear view whose coordinates run from its top.
package final class FlippedClearView: NSView {
    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }
}

