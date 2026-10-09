package import AppKit
package import FabricCore

/// Room › Room Info in the inspector (ES 1.8.1, 1.8.2): the room's settings form (or the line saying they cannot be
/// read) below the room's other forms, one standard button each: Invite People (FabricUI's invite form), Media and Files
/// (the room's gallery), Report Room (FabricUI's report form) and, for a space, Explore Space (FabricUI's space
/// explorer). The buttons are in the key-view loop and labelled, so every form is reachable from the keyboard and by
/// VoiceOver through Room Info.
///
/// ```swift
/// let info = RoomInfoController(room: room, isSpace: false, form: FormHosting.roomSettings(model), actions: actions)
/// inspector.show(.roomInfo(room), controller: info)
/// ```
package final class RoomInfoController: NSViewController {
    /// The room.
    package let room: RoomId
    /// Whether the room is a space.
    package let isSpace: Bool
    /// The settings form, or the line in its place.
    private let form: NSViewController
    /// What the buttons do.
    private let actions: RoomInfoActions
    /// Invite People.
    package let inviteButton = NSButton(title: AppCopy.invitePeople, target: nil, action: nil)
    /// Media and Files.
    package let galleryButton = NSButton(title: AppCopy.mediaAndFiles, target: nil, action: nil)
    /// Report Room.
    package let reportButton = NSButton(title: AppCopy.reportRoom, target: nil, action: nil)
    /// Explore Space, shown for spaces only.
    package let exploreButton = NSButton(title: AppCopy.exploreSpace, target: nil, action: nil)

    /// The information of `room` with `form` below its buttons, which do `actions`.
    package init(room: RoomId, isSpace: Bool, form: NSViewController, actions: RoomInfoActions) {
        self.room = room
        self.isSpace = isSpace
        self.form = form
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The buttons in a column at the top, the form below them.
    package override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 600))
        let buttons = [inviteButton, galleryButton, reportButton] + (isSpace ? [exploreButton] : [])
        let selectors: [Selector] = [#selector(invite(_:)), #selector(showGallery(_:)), #selector(report(_:)), #selector(explore(_:))]
        for (button, selector) in zip(buttons, selectors) {
            button.target = self
            button.action = selector
            button.setAccessibilityLabel(button.title)
        }
        let stack = NSStackView(views: buttons)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 8, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = true
        addChild(form)
        container.addSubview(stack)
        container.addSubview(form.view)
        view = container
    }

    /// The buttons at the top, the form in the rest.
    package override func viewDidLayout() {
        super.viewDidLayout()
        guard let stack = view.subviews.first(where: { $0 is NSStackView }) else {
            return
        }
        let height = stack.fittingSize.height
        stack.frame = NSRect(x: 0, y: view.bounds.height - height, width: view.bounds.width, height: height)
        form.view.frame = NSRect(x: 0, y: 0, width: view.bounds.width, height: max(view.bounds.height - height, 0))
    }

    /// Invite People.
    @objc package func invite(_ sender: Any?) {
        actions.invite(room)
    }

    /// Media and Files.
    @objc package func showGallery(_ sender: Any?) {
        actions.gallery(room)
    }

    /// Report Room.
    @objc package func report(_ sender: Any?) {
        actions.report(room)
    }

    /// Explore Space.
    @objc package func explore(_ sender: Any?) {
        actions.explore(room)
    }
}

/// What Room Info's buttons do.
package struct RoomInfoActions {
    /// Opens the invite form of a room.
    package let invite: (RoomId) -> Void
    /// Opens the gallery of a room.
    package let gallery: (RoomId) -> Void
    /// Opens the report form of a room.
    package let report: (RoomId) -> Void
    /// Opens the explorer of a space.
    package let explore: (RoomId) -> Void

    /// Actions from their closures.
    package init(invite: @escaping (RoomId) -> Void, gallery: @escaping (RoomId) -> Void, report: @escaping (RoomId) -> Void, explore: @escaping (RoomId) -> Void) {
        self.invite = invite
        self.gallery = gallery
        self.report = report
        self.explore = explore
    }
}
