package import AppKit
package import FabricCore
package import FabricPresentation
package import FabricUI

/// Room › Room Info in the inspector (ES 1.8.1, 1.8.2): the room's settings form (or the line saying they cannot be
/// read) below the room's other forms, one standard button each: Invite People (FabricUI's invite form), Media and Files
/// (the room's gallery), Report Room (FabricUI's report form) and, for a space, Explore Space (FabricUI's space
/// explorer). The buttons are in the key-view loop and labelled, so every form is reachable from the keyboard and by
/// VoiceOver through Room Info.
///
/// ```swift
/// let info = RoomInfoController(room: room, buttons: [.invite, .gallery, .report], settings: .form(model), actions: actions)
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
    package let inviteButton = NSButton(title: AppCopy.invitePeople, target: nil, action: nil)
    /// Media and Files.
    package let galleryButton = NSButton(title: AppCopy.mediaAndFiles, target: nil, action: nil)
    /// Report Room.
    package let reportButton = NSButton(title: AppCopy.reportRoom, target: nil, action: nil)
    /// Explore Space, shown for spaces only.
    package let exploreButton = NSButton(title: AppCopy.exploreSpace, target: nil, action: nil)

    /// The information of `room` with `settings` below the offered `buttons`, which do `actions`; the form's Choose
    /// Photo… asks `chooser` for a picture.
    package init(room: RoomId, buttons: Set<RoomInfoButton>, settings: RoomInfoSettings, actions: RoomInfoActions, chooser: any FileChoosing) {
        self.room = room
        self.buttons = buttons
        self.settings = settings
        form =
            switch settings {
            case .form(let model): FormHosting.roomSettings(model, chooser: chooser)
            case .unavailable: StatusLineController(text: AppCopy.roomInfoUnavailable)
            }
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
        let all: [(RoomInfoButton, NSButton, Selector)] = [
            (.invite, inviteButton, #selector(invite(_:))), (.gallery, galleryButton, #selector(showGallery(_:))),
            (.report, reportButton, #selector(report(_:))), (.explore, exploreButton, #selector(explore(_:))),
        ]
        let shown = all.filter { buttons.contains($0.0) }
        for (_, button, selector) in shown {
            button.target = self
            button.action = selector
            button.setVoiceOverLabel(button.title)
        }
        let stack = NSStackView(views: shown.map(\.1))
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

/// A button of Room Info.
package enum RoomInfoButton: Hashable, CaseIterable {
    /// Invite People.
    case invite
    /// Media and Files.
    case gallery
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
                case .gallery: true
                case .report: capabilities.availability(of: .report) == .offered
                case .explore: isSpace && capabilities.availability(of: .browseSpace) == .offered
                }
            })
    }
}
