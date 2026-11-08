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
        var top: CGFloat = 0
        if let header = slots.controller(in: .header) {
            header.view.isHidden = !showsHeader
            if showsHeader {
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
        slots.controller(in: .overlay)?.view.frame = CGRect(x: 0, y: overlayTop, width: bounds.width, height: max(bounds.height - overlayTop, 0))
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

    /// Puts `controller` in `slot`, replacing what it held.
    package func fill(_ slot: ContentPaneSlot, with controller: NSViewController) {
        clear(slot)
        filled[slot] = controller
        card.install(controller, above: true)
    }

    /// Empties `slot`.
    package func clear(_ slot: ContentPaneSlot) {
        guard let controller = filled.removeValue(forKey: slot) else {
            return
        }
        card.uninstall(controller)
    }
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

/// The views W14.13 registers for a locked account (DESIGN.md 3.3, CR-W14-25): one in place of the sidebar's list, one in
/// place of the transcript. The shell shows them while the window's account is `session(.restricted(.locked))` and
/// takes them out when the session is active again.
///
/// ```swift
/// window.lockedSlots.register(LockedAccountViews(sidebar: lockedList, pane: lockedPane))
/// ```
@MainActor
package final class LockedAccountSlots {
    /// The registered views, once registered.
    package private(set) var views: LockedAccountViews?
    /// Where the sidebar's stand-in goes.
    private let sidebarHost: NSView
    /// Where the pane's stand-in goes.
    private let paneHost: NSView
    /// Whether the stand-ins show.
    package private(set) var state = LockedAccountState.active
    /// The views the stand-ins hid, which were showing before: only these show again when the lock lifts, so a view
    /// its owner had hidden (an idle status label, an empty notice) stays hidden.
    private var covered: [NSView] = []

    /// Slots over the sidebar's and the pane's views.
    package init(sidebarHost: NSView, paneHost: NSView) {
        self.sidebarHost = sidebarHost
        self.paneHost = paneHost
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

    /// Covers the list and the transcript with the stand-ins and hides what they cover.
    private func install() {
        guard let views else {
            return
        }
        cover(sidebarHost, with: views.sidebar)
        cover(paneHost, with: views.pane)
    }

    /// Takes the stand-ins out and shows what they covered.
    private func remove() {
        guard let views else {
            return
        }
        views.sidebar.removeFromSuperview()
        views.pane.removeFromSuperview()
        covered.forEach { $0.isHidden = false }
        covered = []
    }

    /// Puts `view` over `host`'s whole bounds and hides `host`'s other subviews, remembering the ones that showed.
    private func cover(_ host: NSView, with view: NSView) {
        for subview in host.subviews where subview !== view && !subview.isHidden {
            subview.isHidden = true
            covered.append(subview)
        }
        view.frame = host.bounds
        view.autoresizingMask = [.width, .height]
        view.isHidden = false
        host.addSubview(view)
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
