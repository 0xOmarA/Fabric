package import AppKit
package import FabricComponents
internal import FabricStrings
package import FabricUI

/// The list pane's content for a shown account (ES 1.8.2, DESIGN.md 3.3.3): the room list. The spaces moved to the
/// window's rail (`RailView`), outside the list pane, so collapsing the pane leaves them.
package final class SessionSidebarController: ProgrammaticViewController {
    package let list: RoomListViewController
    /// The view shown in the list's place (the Mentions list, DESIGN.md 3.5.6), or nil while the room list shows.
    package private(set) var replacement: NSViewController?
    private let unreadDivider = NSBox()
    /// The window's notices at the list pane's foot [C36] (`WindowHealth`'s footer), which AppKit places as the pane's
    /// bottom accessory: at times over the pane's content, at times with the content stacked above it.
    package weak var foot: NSView? {
        didSet {
            placeFoot()
        }
    }
    /// How much of the pane's content the foot covers, from the content's bottom edge, 0 when it covers none (no notice,
    /// or AppKit stacked the content above it). Every view the pane shows ends above it, so no row draws or takes a click
    /// under a notice and the last row scrolls clear of them: the room list through its `footerHeight`, any view in its
    /// place through the host (`ListContentHost.footInset`). Measured from where the foot and the content are, never
    /// from the notices' own height: a list that reserved that height while AppKit stacked it above the foot left an
    /// empty band as tall as the notices (rebuilt UI, real window, 2026-11-23).
    package private(set) var footInset: CGFloat = 0 {
        didSet {
            guard footInset != oldValue else {
                return
            }
            list.footerHeight = footInset
            (viewIfLoaded as? ListContentHost)?.footInset = footInset
        }
    }

    /// Measures again how much of the content the foot covers; `WindowHealth` calls it whenever AppKit placed, resized,
    /// showed or hid the foot, and every layout of the pane's content does. Returns whether the cover changed.
    @discardableResult
    package func placeFoot() -> Bool {
        let before = footInset
        let shown = foot.map { !$0.isHiddenOrHasHiddenAncestor && $0.bounds.height > 0 } ?? false
        if list.footerShown != shown {
            list.footerShown = shown
        }
        footInset = viewIfLoaded.map { SessionSidebarController.cover(of: foot, over: $0) } ?? 0
        return footInset != before
    }

    /// The part of `view`'s bounds, from its bottom edge, that `foot` covers: 0 with no foot, a hidden or empty one,
    /// one outside the view's hierarchy, or one that does not reach into the view.
    package static func cover(of foot: NSView?, over view: NSView) -> CGFloat {
        guard let foot, !foot.isHiddenOrHasHiddenAncestor, foot.bounds.height > 0, view.bounds.height > 0, foot.ancestorShared(with: view) != nil else {
            return 0
        }
        let covered = foot.convert(foot.bounds, to: view).intersection(view.bounds)
        guard !covered.isNull, covered.height > 0.5, covered.width > 0.5 else {
            return 0
        }
        let top = view.isFlipped ? view.bounds.maxY - covered.minY : covered.maxY
        return min(max(top - view.bounds.minY, 0), view.bounds.height)
    }

    /// The pane's content over `list`.
    package init(list: RoomListViewController) {
        self.list = list
        super.init()
    }

    /// The list over the wash: the table and its scroll view draw no background of their own, so the wash shows
    /// (2.9.5), and the list draws its own roles in the window's appearance (the pane's views never take a forced one,
    /// `PaneTone`).
    package override func loadView() {
        addChild(list)
        let host = ListContentHost(content: list.view, size: ListContentHost.sidebarSize)
        host.footInset = footInset
        unreadDivider.boxType = .separator
        unreadDivider.setAccessibilityElement(false)
        view = host
    }

    /// The content's frame or the foot's may have moved: the cover is measured again.
    package override func viewDidLayout() {
        super.viewDidLayout()
        placeFoot()
        let x = view.userInterfaceLayoutDirection == .rightToLeft ? 0 : view.bounds.width - 1
        unreadDivider.frame = CGRect(x: x, y: 0, width: 1, height: view.bounds.height)
    }

    /// Shows `controller` in the room list's place, or the room list again with nil. The room list keeps its scope,
    /// filter, selection and scroll position underneath.
    package func showReplacement(_ controller: NSViewController?) {
        guard controller !== replacement else {
            return
        }
        let host = view as? ListContentHost
        if let shown = replacement {
            host?.show(nil)
            shown.removeFromParent()
        }
        replacement = controller
        if let controller {
            addChild(controller)
        }
        host?.show(controller?.view)
        // All unreads covers the sidebar's own edge with the same dark field
        // as the conversation. Keep the two streams of messages distinct.
        unreadDivider.removeFromSuperview()
        if controller is UnreadsListViewController {
            host?.addSubview(unreadDivider)
        }
    }
}

/// The pane with no conversation open while conversations have unread messages (A61): it counts them and offers View
/// Unreads, which shows their messages without opening a conversation; nothing opens or is marked read by itself.
@MainActor
enum UnreadsWaitingCard {
    enum State: Equatable {
        case waiting(Int, [CatchUpView.Choice])
        case choosing(canOpen: Bool)
        case caughtUp
    }

    /// Identifies this use of the replacement slot among ordinary conversation tabs.
    private static let identifier = NSUserInterfaceItemIdentifier("unreads-waiting-state")

    /// Whether this state still owns the pane's replacement slot.
    static func isShown(in pane: RoomPaneController) -> Bool {
        pane.tabContent?.view.identifier == identifier
    }

    /// Entering the list never opens a message. Only the next explicit choice does.
    static func show(in pane: RoomPaneController, state: State, list: UnreadsListViewController?, session: AccountSession) {
        let title: String
        let body: String
        var actions: [StateAction] = []
        switch state {
        case .waiting(let count, let choices):
            let content = pane.tabContent?.view as? CatchUpView ?? CatchUpView()
            content.open = { [weak session, weak pane, weak content] room in
                guard let session, session.drawsInWindow, session.shownRoom == nil,
                      let content, pane?.tabContent?.view === content, !content.isHiddenOrHasHiddenAncestor else { return }
                if let room { session.openFromConversationList(room, origin: .pointer) }
                else { session.showUnreads() }
            }
            content.show(count: count, choices: choices, avatars: session.avatars)
            if pane.tabContent?.view !== content { present(content, in: pane) }
            return
        case .choosing(let canOpen):
            title = L10n.unreadsHeader()
            body = L10n.unreadsChoose()
            if canOpen {
                actions.append(StateAction(title: L10n.unreadsOpenFirst()) { [weak list] in list?.openFirst() })
            }
        case .caughtUp:
            title = L10n.unreadsEmptyTitle()
            body = L10n.unreadsEmptyLine()
        }
        if let list {
            actions.append(StateAction(title: L10n.unreadsShowRooms()) { [weak list] in list?.showRooms() })
        }
        let content = TextStateView(
            title: title, body: body, actions: actions,
            appearance: DesignAppearance(pane.view.effectiveAppearance))
        present(content, in: pane)
    }

    private static func present(_ content: NSView, in pane: RoomPaneController) {
        content.identifier = identifier
        content.frame = pane.body.bounds
        content.autoresizingMask = [.width, .height]
        let controller = NSViewController()
        controller.view = content
        pane.showStatus("")
        pane.showTabContent(controller)
    }

    /// Restores the ordinary no-selection status while this state owns the slot.
    static func dismiss(in pane: RoomPaneController) {
        guard isShown(in: pane) else { return }
        pane.showStatus(AppCopy.noRoomSelected)
    }
}

/// The empty account supplies C38 to the pane's existing replacement slot. The slot's normal
/// lifecycle removes it when another status, draft or tab takes over.
@MainActor
enum FirstConversationCard {
    /// Identifies this use of the replacement slot among ordinary conversation tabs.
    private static let identifier = NSUserInterfaceItemIdentifier("first-conversation-state")

    /// Whether this state still owns the pane's replacement slot.
    static func isShown(in pane: RoomPaneController) -> Bool {
        pane.tabContent?.view.identifier == identifier
    }

    /// Shows the first-conversation actions across the roomless pane.
    static func show(in pane: RoomPaneController, actions: [StateAction]) {
        let content = SidebarNewAccountState.card(actions: actions, appearance: DesignAppearance(pane.view.effectiveAppearance))
        content.identifier = identifier
        content.frame = pane.body.bounds
        content.autoresizingMask = [.width, .height]
        let controller = NSViewController()
        controller.view = content
        pane.showStatus("")
        pane.showTabContent(controller)
    }

    /// Restores the ordinary no-selection status while the empty account owns the slot.
    static func dismiss(in pane: RoomPaneController) {
        guard isShown(in: pane) else { return }
        pane.showStatus(AppCopy.noRoomSelected)
    }
}
