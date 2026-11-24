public import AppKit

/// The conversation card's content (DESIGN.md 3.3.3, C30): the header slot at the top (the 78 pt header [S7]), the
/// status card under it (tier-3 banners [S20], [C37]), the conversation itself (the room pane's transcript and
/// composer), the composer slot at the bottom (the composer [C55] or a replacement bar [C60] once their packages land),
/// and the overlay above the transcript and below the header (the New Message pane [S17], the photo grid [C43]).
///
/// The slots are laid out by frame, top to bottom; an empty slot takes no height, and a hidden header takes none, so
/// the "No Conversation Selected" state is the pane alone.
///
/// ```swift
/// let card = ConversationCardController(pane: roomPane)
/// card.slots.fill(.header, with: headerController)
/// card.slots.fill(.overlay, with: newMessagePane)
/// ```
open class ConversationCardSlotsController: NSViewController {
    /// Initial size until the split controller places the card.
    private static let initialSize = CGSize(width: 800, height: 600)
    /// The conversation's own controller: the transcript and its composer, or a status line.
    package let pane: NSViewController
    /// Height of the header supplied by the host.
    private let headerHeight: CGFloat
    /// The slots later packages fill.
    package private(set) lazy var slots = ContentPaneSlots(card: self)
    /// Whether the header slot shows (a conversation is shown).
    package var showsHeader = false {
        didSet {
            guard showsHeader != oldValue else {
                return
            }
            viewIfLoaded?.needsLayout = true
        }
    }
    /// Where the overlay lies: under the header (the photo grid), or over the whole card in the header's place, the
    /// conversation laid out under the height it covers (New Message, whose title and To rows take the header's place
    /// above the conversation with the chosen people, 3.17.1).
    package var overlayReach = OverlayReach.belowHeader {
        didSet {
            guard overlayReach != oldValue else {
                return
            }
            viewIfLoaded?.needsLayout = true
        }
    }

    /// A card over `pane`.
    package init(pane: NSViewController, headerHeight: CGFloat) {
        self.headerHeight = headerHeight
        self.pane = pane
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// A clear, flipped container with the pane in it. The pane draws only inside its own frame, under the header: since
    /// macOS 14 a view's drawing is not clipped to its bounds, and a tab's surface that fills the rectangle it is asked to
    /// redraw (Threads, Pins, Files) painted the card's colour over the header and its tab row (the owner's report of
    /// 2026-11-24), which lie beneath the pane in drawing order.
    override public func loadView() {
        let container = ConversationCardContent(frame: CGRect(origin: .zero, size: Self.initialSize))
        addChild(pane)
        pane.view.clipsToBounds = true
        container.addSubview(pane.view)
        view = container
    }

    /// Lays the slots and the pane out by frame.
    override public func viewDidLayout() {
        super.viewDidLayout()
        let bounds = view.bounds
        let replacedHeader: CGFloat? =
            switch overlayReach {
            case .inPlaceOfHeader(let height) where slots.controller(in: .overlay) != nil: height
            case .inPlaceOfHeader, .belowHeader: nil
            }
        var top: CGFloat = replacedHeader ?? 0
        if let header = slots.controller(in: .header) {
            header.view.isHidden = !showsHeader || replacedHeader != nil
            if replacedHeader == nil, showsHeader {
                header.view.frame = CGRect(x: 0, y: 0, width: bounds.width, height: headerHeight)
                top = headerHeight
            }
        }
        let overlayTop = top
        if let status = slots.controller(in: .statusCard) {
            let height = status.view.fittingSize.height
            status.view.frame = CGRect(x: 0, y: top, width: bounds.width, height: height)
            top += height
        }
        var bottom = bounds.height
        if let composer = slots.controller(in: .composer) {
            let height = composer.view.fittingSize.height
            bottom -= height
            composer.view.frame = CGRect(x: 0, y: bottom, width: bounds.width, height: height)
        }
        pane.view.frame = CGRect(x: 0, y: top, width: bounds.width, height: max(bottom - top, 0))
        let overlayFrom = replacedHeader == nil ? overlayTop : 0
        slots.controller(in: .overlay)?.view.frame = CGRect(x: 0, y: overlayFrom, width: bounds.width, height: max(bounds.height - overlayFrom, 0))
    }

    /// Adds a slot's controller and its view.
    fileprivate func install(_ controller: NSViewController, above: Bool) {
        addChild(controller)
        view.addSubview(controller.view, positioned: above ? .above : .below, relativeTo: above ? nil : pane.view)
        view.needsLayout = true
    }

    /// Removes a slot's controller and its view.
    fileprivate func uninstall(_ controller: NSViewController) {
        controller.view.removeFromSuperview()
        controller.removeFromParent()
        view.needsLayout = true
    }
}

/// The places of the conversation card that packages fill without editing the shell (DESIGN.md 3.3.3, CR-W14-1).
///
/// ```swift
/// slots.fill(.composer, with: composerController)
/// slots.clear(.overlay)
/// ```
@MainActor
package final class ContentPaneSlots {
    /// The card the slots belong to.
    private unowned let card: ConversationCardSlotsController
    /// What each slot holds.
    private var filled: [ContentPaneSlot: NSViewController] = [:]

    /// The slots of `card`.
    package init(card: ConversationCardSlotsController) {
        self.card = card
    }

    /// What `slot` holds, if anything.
    package func controller(in slot: ContentPaneSlot) -> NSViewController? {
        filled[slot]
    }

    /// Puts `controller` in `slot`, replacing what it held. The header stays before the transcript in accessibility order.
    package func fill(_ slot: ContentPaneSlot, with controller: NSViewController) {
        clear(slot)
        filled[slot] = controller
        card.install(controller, above: slot != .header)
    }

    /// Empties `slot`.
    package func clear(_ slot: ContentPaneSlot) {
        guard let controller = filled.removeValue(forKey: slot) else {
            return
        }
        card.uninstall(controller)
    }
}

/// Where the conversation card's overlay lies.
nonisolated package enum OverlayReach: Sendable, Equatable {
    /// Under the header, over the conversation.
    case belowHeader
    /// Over the whole card, in place of the header: the conversation is laid out under the height the overlay's own
    /// header covers.
    case inPlaceOfHeader(CGFloat)
}

/// A slot of the conversation card.
nonisolated package enum ContentPaneSlot: Sendable, Hashable, CaseIterable {
    /// The 78 pt header [S7], [C35].
    case header
    /// The status card under the header [S20], [C37].
    case statusCard
    /// The bottom composer [C55] or replacement bar [C60].
    case composer
    /// The view above the transcript and below the header.
    case overlay
}
