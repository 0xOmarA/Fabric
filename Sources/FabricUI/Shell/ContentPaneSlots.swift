package import AppKit

/// The three places of the conversation pane that later packages fill without editing the shell (DESIGN.md 3.3,
/// CR-W14-1): the status card at the top [C20], the composer or its replacement bar at the bottom [C13] [C14], and the
/// overlay above the transcript and below the toolbar (the reply overlay [C27], the photo grid [C25], the edit dim
/// [C26] and the New Message pane [S17]).
///
/// The card and the composer are accessories of the content split item, so the transcript scrolls beneath them with the
/// soft scroll edge and its insets follow their heights (P2, 4.2: `automaticallyAppliesContentInsets = false`, the
/// composer spanning the transcript to the window's bottom edge). The overlay is a view over the pane's own view, in
/// front of the transcript.
///
/// ```swift
/// slots.fill(.composer, with: composerController)
/// slots.fill(.overlay, with: replyOverlay)
/// slots.clear(.overlay)
/// ```
@MainActor
package final class ContentPaneSlots {
    /// The content split item the accessories belong to.
    private let item: NSSplitViewItem
    /// What each slot holds.
    private var filled: [ContentPaneSlot: NSViewController] = [:]

    /// The slots of `item`, the conversation's split item.
    package init(item: NSSplitViewItem) {
        self.item = item
    }

    /// What `slot` holds, if anything.
    package func controller(in slot: ContentPaneSlot) -> NSViewController? {
        filled[slot]
    }

    /// Puts `controller` in `slot`, replacing what it held.
    package func fill(_ slot: ContentPaneSlot, with controller: NSViewController) {
        clear(slot)
        filled[slot] = controller
        switch slot {
        case .statusCard:
            item.addTopAlignedAccessoryViewController(Self.accessory(holding: controller))
        case .composer:
            item.addBottomAlignedAccessoryViewController(Self.accessory(holding: controller))
        case .overlay:
            let pane = item.viewController
            pane.addChild(controller)
            let view = controller.view
            view.translatesAutoresizingMaskIntoConstraints = false
            pane.view.addSubview(view, positioned: .above, relativeTo: nil)
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: pane.view.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: pane.view.trailingAnchor),
                view.topAnchor.constraint(equalTo: pane.view.topAnchor),
                view.bottomAnchor.constraint(equalTo: pane.view.bottomAnchor),
            ])
        }
    }

    /// Empties `slot`.
    package func clear(_ slot: ContentPaneSlot) {
        guard let controller = filled.removeValue(forKey: slot) else {
            return
        }
        switch slot {
        case .statusCard:
            item.topAlignedAccessoryViewControllers.removeAll { Self.holds($0, controller) }
        case .composer:
            item.bottomAlignedAccessoryViewControllers.removeAll { Self.holds($0, controller) }
        case .overlay:
            controller.view.removeFromSuperview()
            controller.removeFromParent()
        }
    }

    /// An accessory holding `controller` with the soft edge, insets left to the shell.
    private static func accessory(holding controller: NSViewController) -> NSSplitViewItemAccessoryViewController {
        let accessory = NSSplitViewItemAccessoryViewController()
        accessory.automaticallyAppliesContentInsets = false
        if #available(macOS 26.1, *) {
            accessory.preferredScrollEdgeEffectStyle = .soft
        }
        accessory.addChild(controller)
        accessory.view = controller.view
        return accessory
    }

    /// Whether `accessory` holds `controller`.
    private static func holds(_ accessory: NSSplitViewItemAccessoryViewController, _ controller: NSViewController) -> Bool {
        accessory.children.contains { $0 === controller }
    }
}

/// A slot of the conversation pane.
nonisolated package enum ContentPaneSlot: Sendable, Hashable, CaseIterable {
    /// The top-aligned status card [C20].
    case statusCard
    /// The bottom-aligned composer [C13] or replacement bar [C14].
    case composer
    /// The view above the transcript and below the toolbar.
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
        for (host, view) in [(sidebarHost, views.sidebar), (paneHost, views.pane)] {
            view.removeFromSuperview()
            host.subviews.forEach { $0.isHidden = false }
        }
    }

    /// Puts `view` over `host`'s whole bounds and hides `host`'s other subviews.
    private func cover(_ host: NSView, with view: NSView) {
        host.subviews.forEach { $0.isHidden = true }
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
