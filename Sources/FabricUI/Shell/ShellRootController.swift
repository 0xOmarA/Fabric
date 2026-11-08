package import AppKit

/// The main window's content view controller (DESIGN.md 3.3.1, 3.3.3, C30): its view is the field, the window's root,
/// holding exactly two children: the rail from x 0 to 72 below the band, and the split view from x 72 to the trailing
/// edge. The list pane and the cards sit in the split view; the field shows in the band, the rail, the gutters and the
/// corners outside the rounded list pane.
///
/// In the floating layout the split view stops 8 pt above the window's bottom and each card insets itself 8 pt from the
/// list pane, the rail or the window's trailing edge and 4 pt from an edge it shares with the other card, so every
/// gutter is 8 pt of field. Below 980 pt, or when `ShellLayout.floatingAllowed` is false, the shell goes edge to edge
/// (2.9.12): no gutters, and the corners 2.4 gives that layout. In full screen the gutters stay and the cards keep fixed
/// 12 pt corners.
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
    /// The docked call bar along the window's foot, under the rail, the list pane and the cards, while a call's window
    /// is hidden (DESIGN.md 3.25.2, Slack's docked huddle bar): the rail and the split view stop above it.
    package var dockBar: NSView? {
        didSet {
            guard dockBar !== oldValue else {
                return
            }
            oldValue?.removeFromSuperview()
            if let bar = dockBar {
                field.addSubview(bar)
            }
            field.needsLayout = true
            viewIfLoaded?.needsLayout = true
        }
    }
    /// The docked bar's height.
    package static let dockBarHeight: CGFloat = 56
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
        rail.attach(field: field, options: options)
        split.layoutChanged = { [weak self] in
            self?.placeCards()
        }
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

    /// Places the rail and the split view, then the cards.
    override package func viewDidLayout() {
        super.viewDidLayout()
        let bounds = field.bounds
        let band = FabricMetric[.toolbarBand]
        let railWidth = FabricMetric[.railWidth]
        layout = Self.layout(width: bounds.width, fullScreen: isFullScreen)
        split.windowWidth = bounds.width
        let gutter = layout == .edgeToEdge ? 0 : FabricMetric[.cardGutter]
        let bar = dockBar == nil ? 0 : Self.dockBarHeight
        rail.frame = CGRect(x: 0, y: band, width: railWidth, height: max(bounds.height - band - bar, 0))
        split.view.frame = CGRect(x: railWidth, y: band, width: max(bounds.width - railWidth, 0), height: max(bounds.height - band - gutter - bar, 0))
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

    /// Gives each card its insets and placement, and the list pane its corners, for the layout and what is open.
    private func placeCards() {
        let floating = layout != .edgeToEdge
        let gutter = floating ? FabricMetric[.cardGutter] : 0
        let shared = floating ? FabricMetric[.cardSharedInset] : 0
        let rightShown = split.isRightCardShown
        let listShown = !split.listItem.isCollapsed
        listPane.corners = floating ? .floating : .edgeToEdge
        conversationCard.insets = CardInsets(leading: gutter, trailing: rightShown ? shared : gutter)
        conversationCard.card.placement = CardPlacement(layout: layout, isLeadingPane: !listShown, isTrailingPane: !rightShown, follows: listShown ? .listPane : .field)
        rightCard.insets = CardInsets(leading: shared, trailing: gutter)
        rightCard.card.placement = CardPlacement(layout: layout, isLeadingPane: false, isTrailingPane: true, follows: .card)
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

    /// Frames the card by the insets at once, so a change of what is open never waits for another layout pass.
    private func placeCard() {
        let bounds = view.bounds
        card.frame = CGRect(x: insets.leading, y: 0, width: max(bounds.width - insets.leading - insets.trailing, 0), height: bounds.height)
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

/// A view that clips its subviews to the list pane's corners (2.4): 12 pt at all four floating, at the top leading
/// corner only edge to edge, the circular corners `PaneCorners.path(in:)` draws the wash in.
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

    /// The layer's corner radius and the corners it rounds (the layer's y runs up, so the top is `maxY`).
    private func applyCorners() {
        layer?.cornerRadius = FabricMetric[.cardRadius]
        let leadingTop: CACornerMask = userInterfaceLayoutDirection == .rightToLeft ? .layerMaxXMaxYCorner : .layerMinXMaxYCorner
        switch corners {
        case .floating: layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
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
