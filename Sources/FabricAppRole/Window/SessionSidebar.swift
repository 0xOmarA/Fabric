package import AppKit
package import FabricUI

/// The sidebar of a shown account (ES 1.8.2): the spaces rail beside the room list. Choosing Home or a space in the
/// rail, or Go › Space 1 to 9, filters the list to that space's rooms.
///
/// ```swift
/// sidebar.show(SessionSidebarController(rail: session.rail, list: session.list))
/// ```
package final class SessionSidebarController: NSViewController {
    /// The rail's width.
    package static let railWidth: CGFloat = 56

    /// The spaces rail.
    package let rail: SpacesRailViewController
    /// The room list.
    package let list: RoomListViewController

    /// The sidebar of `rail` and `list`.
    package init(rail: SpacesRailViewController, list: RoomListViewController) {
        self.rail = rail
        self.list = list
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Puts the rail and the list into one container.
    package override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 600))
        addChild(rail)
        addChild(list)
        container.addSubview(rail.view)
        container.addSubview(list.view)
        view = container
    }

    /// The rail on the left at its width, the list in the rest.
    package override func viewDidLayout() {
        super.viewDidLayout()
        let bounds = view.bounds
        let railWidth = min(Self.railWidth, bounds.width)
        rail.view.frame = NSRect(x: 0, y: 0, width: railWidth, height: bounds.height)
        list.view.frame = NSRect(x: railWidth, y: 0, width: max(bounds.width - railWidth, 0), height: bounds.height)
    }
}
