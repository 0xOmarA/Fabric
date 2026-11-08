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

    /// The list fills the pane.
    package override func viewDidLayout() {
        super.viewDidLayout()
        list.view.frame = view.bounds
    }
}
