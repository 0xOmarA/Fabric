package import AppKit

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
package final class ConversationCardController: NSViewController {
    /// The conversation's own controller: the transcript and its composer, or a status line.
    package let pane: NSViewController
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
    package init(pane: NSViewController) {
        self.pane = pane
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// A clear, flipped container with the pane in it.
    override package func loadView() {
        let container = FlippedClearView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        addChild(pane)
        container.addSubview(pane.view)
        view = container
    }

    /// Lays the slots and the pane out by frame.
    override package func viewDidLayout() {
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
                header.view.frame = CGRect(x: 0, y: 0, width: bounds.width, height: ConversationHeaderView.height)
                top = ConversationHeaderView.height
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
    private unowned let card: ConversationCardController
    /// What each slot holds.
    private var filled: [ContentPaneSlot: NSViewController] = [:]

    /// The slots of `card`.
    package init(card: ConversationCardController) {
        self.card = card
    }

    /// What `slot` holds, if anything.
    package func controller(in slot: ContentPaneSlot) -> NSViewController? {
        filled[slot]
    }

    /// Puts `controller` in `slot`, replacing what it held. The header precedes the pane in accessibility order,
    /// so showing a transcript or composer control cannot move the header in the tree.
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

/// The views W14.13 registers for a locked account (DESIGN.md 3.3, 3.20.6, CR-W14-25): one in place of the sidebar's
/// list, one in place of the transcript. The shell shows them while the window's account is
/// `session(.restricted(.locked))` and takes them out when the session is active again.
///
/// Each side is a `LockedAccountHost`: the view the stand-in goes in and the one subview of it that holds everything its
/// owner draws. The lock hides that body whole, so whatever the owner shows, hides or adds inside it while the lock
/// holds (the conversation a relaunch restores, a room a link or Next Room shows, "No Conversation Selected") stays out
/// of sight, out of VoiceOver and out of the key-view loop. When the lock lifts the body shows again exactly as its owner
/// left it; the slots never touch the views inside it.
///
/// ```swift
/// let slots = LockedAccountSlots(sidebar: LockedAccountHost(view: sidebar.view, body: sidebar.body), pane: ...)
/// window.lockedSlots.register(LockedAccountViews(sidebar: lockedList, pane: lockedPane))
/// ```
@MainActor
package final class LockedAccountSlots {
    /// The registered views, once registered.
    package private(set) var views: LockedAccountViews?
    /// The sidebar's host and body.
    private let sidebar: LockedAccountHost
    /// The pane's host and body.
    private let pane: LockedAccountHost
    /// Whether the stand-ins show.
    package private(set) var state = LockedAccountState.active

    /// Slots over the sidebar's and the pane's hosts.
    package init(sidebar: LockedAccountHost, pane: LockedAccountHost) {
        self.sidebar = sidebar
        self.pane = pane
    }

    /// Registers the stand-ins; shown at once when the account is locked already.
    package func register(_ views: LockedAccountViews) {
        if case .locked = state {
            remove()
        }
        self.views = views
        if case .locked = state {
            install()
        }
    }

    /// The account became locked or active.
    package func apply(_ state: LockedAccountState) {
        guard state != self.state else {
            return
        }
        self.state = state
        switch state {
        case .locked: install()
        case .active: remove()
        }
    }

    /// Hides both bodies and puts the stand-ins, once registered, over their hosts.
    private func install() {
        cover(sidebar, with: views?.sidebar)
        cover(pane, with: views?.pane)
    }

    /// Takes the stand-ins out and shows both bodies again.
    private func remove() {
        views?.sidebar.removeFromSuperview()
        views?.pane.removeFromSuperview()
        sidebar.body.isHidden = false
        pane.body.isHidden = false
    }

    /// Hides `host`'s body and puts `view` over the host's whole bounds.
    private func cover(_ host: LockedAccountHost, with view: NSView?) {
        host.body.isHidden = true
        guard let view else {
            return
        }
        view.frame = host.view.bounds
        view.autoresizingMask = [.width, .height]
        view.isHidden = false
        host.view.addSubview(view)
    }
}

/// One side the lock covers: the view a stand-in goes in, and the subview of it that holds everything the side's owner
/// draws, which the owner never hides itself.
@MainActor
package struct LockedAccountHost {
    /// Where the stand-in goes.
    package let view: NSView
    /// What the lock hides whole.
    package let body: NSView

    /// The side `view` whose drawing is all inside `body`.
    package init(view: NSView, body: NSView) {
        self.view = view
        self.body = body
    }
}

/// The two stand-in views of a locked account.
@MainActor
package struct LockedAccountViews {
    /// In place of the sidebar's list.
    package let sidebar: NSView
    /// In place of the transcript and the composer.
    package let pane: NSView

    /// The stand-ins `sidebar` and `pane`.
    package init(sidebar: NSView, pane: NSView) {
        self.sidebar = sidebar
        self.pane = pane
    }
}

/// Whether the window's account is locked (ES 1.4.5).
nonisolated package enum LockedAccountState: Sendable, Equatable {
    /// Active, or restricted otherwise than locked.
    case active
    /// `session(.restricted(.locked))`.
    case locked
}
