package import AppKit
package import FabricComponents

/// The shell's conversation card with its measured header and library slots.
package final class ConversationCardController: ConversationCardSlotsController {
    /// Hosts the room pane and the shell's C35 header.
    package init(pane: NSViewController) {
        super.init(pane: pane, headerHeight: ConversationHeaderView.height)
    }

    /// Controllers are built in code.
    package required init?(coder: NSCoder) { nil }
}

/// The card's header, status, composer and overlay slots.
package typealias ContentPaneSlots = FabricComponents.ContentPaneSlots
/// Which portion of the conversation card an overlay covers.
package typealias OverlayReach = FabricComponents.OverlayReach
/// An individual slot of the conversation card.
package typealias ContentPaneSlot = FabricComponents.ContentPaneSlot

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
