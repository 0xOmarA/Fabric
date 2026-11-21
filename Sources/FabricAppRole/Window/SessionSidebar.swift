package import AppKit
package import FabricUI

/// The list pane's content for a shown account (ES 1.8.2, DESIGN.md 3.3.3): the room list. The spaces moved to the
/// window's rail (`RailView`), outside the list pane, so collapsing the pane leaves them.
///
/// ```swift
/// sidebar.show(SessionSidebarController(list: session.list))
/// ```
package final class SessionSidebarController: NSViewController {
    /// The room list.
    package let list: RoomListViewController
    /// The view shown in the list's place (the Mentions list, DESIGN.md 3.5.6), or nil while the room list shows.
    package private(set) var replacement: NSViewController?

    /// The pane's content over `list`.
    package init(list: RoomListViewController) {
        self.list = list
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The list over the wash: the table and its scroll view draw no background of their own, so the wash shows
    /// (2.9.5), and the list draws its own roles in the window's appearance (the pane's views never take a forced one,
    /// `PaneTone`).
    package override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 600))
        addChild(list)
        container.addSubview(list.view)
        view = container
    }

    /// The list, or the view in its place, fills the pane.
    package override func viewDidLayout() {
        super.viewDidLayout()
        list.view.frame = view.bounds
        replacement?.view.frame = view.bounds
    }

    /// Shows `controller` in the room list's place, or the room list again with nil. The room list keeps its scope,
    /// filter, selection and scroll position underneath.
    package func showReplacement(_ controller: NSViewController?) {
        guard controller !== replacement else {
            return
        }
        if let shown = replacement {
            shown.view.removeFromSuperview()
            shown.removeFromParent()
        }
        replacement = controller
        if let controller {
            addChild(controller)
            view.addSubview(controller.view)
            controller.view.frame = view.bounds
        }
        list.view.isHidden = controller != nil
        view.needsLayout = true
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
