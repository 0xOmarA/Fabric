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
    /// Called with the new content each time it changes.
    package var contentChanged: (InspectorContent) -> Void = { _ in }
    /// Hears the inspector start showing something else, before it does.
    package var contentWillChange: () -> Void = {}
    /// The centered state shown when the inspector has no selected content.
    private let status = TextStateView(title: nil, body: AppCopy.inspectorEmpty, appearance: .light)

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
        let container = NSView()
        container.addSubview(status)
        view = container
    }

    /// Frames the shown controller or the status line.
    package override func viewDidLayout() {
        super.viewDidLayout()
        shown?.view.frame = view.bounds
        status.frame = view.bounds
    }

    /// Shows `controller` as `content`.
    package func show(_ content: InspectorContent, controller: NSViewController) {
        if content != self.content { contentWillChange() }
        remove()
        self.content = content
        contentChanged(content)
        addChild(controller)
        view.addSubview(controller.view)
        shown = controller
        status.isHidden = true
        view.needsLayout = true
    }

    /// Shows nothing (the room it showed is no longer shown).
    package func clear() {
        if content != .empty { contentWillChange() }
        remove()
        content = .empty
        contentChanged(content)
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
    /// The information and settings of this room (Room › Room Info).
    case roomInfo(RoomId)
    /// The results of Edit › Search All Rooms.
    case search
    /// A user's profile (a user pill or link).
    case profile(UserId)
    /// The thread of this root in this room, in the thread card (DESIGN.md C54).
    case thread(RoomId, root: EventId)
    /// Help › Keyboard Shortcuts: Slack's shortcuts pane.
    case shortcuts

    /// The room the content belongs to, if it belongs to one.
    package var room: RoomId? {
        switch self {
        case .members(let room), .roomInfo(let room), .thread(let room, _): room
        case .empty, .search, .profile, .shortcuts: nil
        }
    }
}
