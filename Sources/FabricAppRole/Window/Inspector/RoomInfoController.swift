package import AppKit
internal import FabricComponents
package import FabricCore
package import FabricPresentation
package import FabricUI

/// Room › Room Info in the inspector (ES 1.8.1, 1.8.2): the room's settings form (or the line saying they cannot be
/// read) below the room's other forms, one standard button each: Invite People (FabricUI's invite form), Report Room
/// (FabricUI's report form) and, for a space, Explore Space (FabricUI's space explorer). The room's files are the
/// conversation header's Files tab (DESIGN.md 3.26.4), not a button here. The buttons are in the key-view loop and labelled, so every form is reachable from the keyboard and by
/// VoiceOver through Room Info.
///
/// ```swift
/// let info = RoomInfoController(room: room, buttons: [.invite, .report], settings: .form(model), actions: actions)
/// inspector.show(.roomInfo(room), controller: info)
/// ```
package final class RoomInfoController: NSViewController {
    /// The room.
    package let room: RoomId
    /// The buttons offered: Explore Space for a space, and what the account may do (ES 1.4.7: a guest has no Report Room
    /// and no Explore Space).
    package let buttons: Set<RoomInfoButton>
    /// What the settings part shows: the form's model, which reads the account's capabilities (ES 1.4.7), or the line
    /// saying the settings cannot be read.
    package let settings: RoomInfoSettings
    /// The settings form, or the line in its place.
    private let form: NSViewController
    /// What the buttons do.
    private let actions: RoomInfoActions
    /// Invite People.
    package let inviteButton = ContentButton(title: AppCopy.invitePeople, style: .smallOutlined)
    /// Report Room.
    package let reportButton = ContentButton(title: AppCopy.reportRoom, style: .smallOutlined)
    /// Explore Space, shown for spaces only.
    package let exploreButton = ContentButton(title: AppCopy.exploreSpace, style: .smallOutlined)

    /// The information of `room` with `settings` below the offered `buttons`, which do `actions`; the form's Choose
    /// Photo… asks `chooser` for a picture.
    package init(room: RoomId, buttons: Set<RoomInfoButton>, settings: RoomInfoSettings, actions: RoomInfoActions, chooser: any FileChoosing) {
        self.room = room
        self.buttons = buttons
        self.settings = settings
        form =
            switch settings {
            case .form(let model): FormHosting.roomSettings(model, chooser: chooser)
            case .unavailable: Self.unavailableSettings()
            }
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shares the centered content state when settings could not be read.
    private static func unavailableSettings() -> NSViewController {
        let controller = NSViewController()
        controller.view = TextStateView(title: nil, body: AppCopy.roomInfoUnavailable, appearance: .light)
        return controller
    }

    /// The buttons in a column at the top, the form below them.
    package override func loadView() {
        let container = NSView()
        let all: [(RoomInfoButton, NSButton, Selector)] = [
            (.invite, inviteButton, #selector(invite(_:))), (.report, reportButton, #selector(report(_:))),
            (.explore, exploreButton, #selector(explore(_:))),
        ]
        let shown = all.filter { buttons.contains($0.0) }
        for (_, button, selector) in shown {
            button.target = self
            button.action = selector
            button.setVoiceOverLabel(button.title)
        }
        let stack = AppKitFormLayout.column(shown.map(\.1), spacing: RoomInfoLayoutMetrics.actionGap)
        stack.edgeInsets = NSEdgeInsets(top: RoomInfoLayoutMetrics.top, left: RoomInfoLayoutMetrics.side, bottom: RoomInfoLayoutMetrics.foot, right: RoomInfoLayoutMetrics.side)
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

    /// Report Room.
    @objc package func report(_ sender: Any?) {
        actions.report(room)
    }

    /// Explore Space.
    @objc package func explore(_ sender: Any?) {
        actions.explore(room)
    }
}

/// What Room Info shows below its buttons.
package enum RoomInfoSettings {
    /// The settings form over this model.
    case form(RoomSettingsModel)
    /// The room's settings could not be read from the store; a line says so.
    case unavailable
}

/// What Room Info's buttons do.
package struct RoomInfoActions {
    /// Opens the invite form of a room.
    package let invite: (RoomId) -> Void
    /// Opens the report form of a room.
    package let report: (RoomId) -> Void
    /// Opens the explorer of a space.
    package let explore: (RoomId) -> Void

    /// Actions from their closures.
    package init(invite: @escaping (RoomId) -> Void, report: @escaping (RoomId) -> Void, explore: @escaping (RoomId) -> Void) {
        self.invite = invite
        self.report = report
        self.explore = explore
    }
}

/// A button of Room Info.
package enum RoomInfoButton: Hashable, CaseIterable {
    /// Invite People.
    case invite
    /// Report Room.
    case report
    /// Explore Space.
    case explore

    /// The buttons Room Info offers an account of `capabilities` for a room that is a space when `isSpace`.
    package static func offered(by capabilities: AccountCapabilities, isSpace: Bool) -> Set<RoomInfoButton> {
        Set(
            allCases.filter { button in
                switch button {
                case .invite: capabilities.availability(of: .invite) == .offered
                case .report: capabilities.availability(of: .report) == .offered
                case .explore: isSpace && capabilities.availability(of: .browseSpace) == .offered
                }
            })
    }
}
