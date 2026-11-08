package import AppKit
package import FabricCore
internal import FabricUI

/// The inspector of the main window (ES 1.8.2): the right-hand split item that shows one of the shown room's members,
/// its threads, its information, or the results of Search All Rooms. View › Toggle Inspector shows and hides it; the
/// commands that fill it also show it.
///
/// ```swift
/// inspector.show(.members(room), controller: members)
/// ```
package final class InspectorController: NSViewController {
    /// What the inspector shows.
    package private(set) var content = InspectorContent.empty
    /// The controller shown, if any.
    package private(set) var shown: NSViewController?
    /// The line shown while the inspector shows nothing.
    private let status = NSTextField(wrappingLabelWithString: AppCopy.inspectorEmpty)

    /// An empty inspector.
    package init() {
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Builds the container and its status line.
    package override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 600))
        status.alignment = .center
        status.textColor = LegacyStyle.color(.secondaryLabel)
        status.setAccessibilityRole(.staticText)
        container.addSubview(status)
        view = container
    }

    /// Frames the shown controller or the status line.
    package override func viewDidLayout() {
        super.viewDidLayout()
        shown?.view.frame = view.bounds
        status.frame = NSRect(x: 12, y: view.bounds.height / 2 - 30, width: max(view.bounds.width - 24, 0), height: 60)
    }

    /// Shows `controller` as `content`.
    package func show(_ content: InspectorContent, controller: NSViewController) {
        remove()
        self.content = content
        addChild(controller)
        view.addSubview(controller.view)
        shown = controller
        status.isHidden = true
        view.needsLayout = true
    }

    /// Shows nothing (the room it showed is no longer shown).
    package func clear() {
        remove()
        content = .empty
        status.isHidden = false
        view.needsLayout = true
    }

    /// Removes the shown controller.
    private func remove() {
        shown?.view.removeFromSuperview()
        shown?.removeFromParent()
        shown = nil
    }
}

/// What the inspector shows.
nonisolated package enum InspectorContent: Sendable, Equatable {
    /// Nothing yet.
    case empty
    /// The members of this room (View › Members).
    case members(RoomId)
    /// The threads of this room (View › Threads).
    case threads(RoomId)
    /// The information and settings of this room (Room › Room Info).
    case roomInfo(RoomId)
    /// The results of Edit › Search All Rooms.
    case search
    /// A user's profile (a user pill or link).
    case profile(UserId)
    /// The thread of this root in this room, in the thread card (DESIGN.md C54).
    case thread(RoomId, root: EventId)

    /// The room the content belongs to, if it belongs to one.
    package var room: RoomId? {
        switch self {
        case .members(let room), .threads(let room), .roomInfo(let room), .thread(let room, _): room
        case .empty, .search, .profile: nil
        }
    }
}
