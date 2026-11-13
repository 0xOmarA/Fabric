package import AppKit
package import FabricCore
internal import FabricStrings

/// What New Message's pane asks of the window.
nonisolated package enum NewMessageRequest: Sendable, Equatable {
    /// Open the direct chat with this person: the existing one, or a new one (the window's shared path).
    case directChat(UserId)
    /// The group this pane created was made: show it.
    case groupCreated(RoomId)
    /// Escape: close the pane, change nothing.
    case cancel
}

/// New Message (DESIGN.md 3.17.1, Slack's "New message" with its "To:" field, `people/069`): a pane over the
/// conversation card with the title row "New Message" and the To row under it, the people token field with its
/// suggestions (the people the account shares rooms with first, then the server's user directory; a full Matrix ID
/// matching no one is offered as typed). Start Chat, or Return in the emptied field, starts the conversation: one person
/// opens the direct chat with them (the existing one when there is one), several create a private, encrypted group that
/// invites them. Escape, with the suggestions closed, closes the pane and changes nothing.
///
/// ```swift
/// let pane = NewMessagePaneController(people: suggestions, group: model, server: "example.org", photos: avatars)
/// pane.onRequest = { request in ... }
/// card.slots.fill(.overlay, with: pane)
/// ```
@MainActor
package final class NewMessagePaneController: NSViewController {
    /// The title row's height.
    package static let titleRowHeight: CGFloat = 44
    /// The To row's height with one line of chips.
    package static let toRowHeight: CGFloat = 34
    /// The suggestions panel's width (3.17.1: 360 pt).
    package static let suggestionsWidth: CGFloat = 360

    /// The people token field and its suggestions.
    package let picker: PeoplePicker
    /// Start Chat.
    package let startButton = FormKit.dialogButton(L10n.newMessageStartChat(), style: .green)
    /// The line under the To row: why Start Chat did nothing, or why creating failed.
    package let notice = FormKit.label("", font: FormKit.metaFont, ink: .metaText, lines: 2)
    /// Called with what the pane asks.
    package var onRequest: ((NewMessageRequest) -> Void)?

    /// Creates the group of several people.
    private let group: CreateRoomModel?
    /// Follows the group's creation.
    private var follower: FormFollower?

    /// A pane suggesting people from `people`, naming `server` while its directory is read, creating groups through
    /// `group`, its suggestions pictured from `photos`.
    package init(people: PeopleSuggestionsModel?, group: CreateRoomModel?, server: String, photos: (any SuggestionPhotos)? = nil) {
        let field = PeopleTokenField(placeholder: L10n.newMessageToPlaceholder())
        picker = PeoplePicker(field: field, people: people, server: server, style: .newMessage, photos: photos)
        self.group = group
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The token field.
    package var field: PeopleTokenField {
        picker.field
    }

    /// The pane: the title row, the To row with its hard edge, the suggestions over the body, and Start Chat at the foot.
    override package func loadView() {
        let pane = NewMessagePaneView(fill: .cardBackground, edge: nil, radius: 0)
        // The card places its overlay by frame; the pane's own constraints lay out only what is inside it.
        pane.translatesAutoresizingMaskIntoConstraints = true
        pane.onCancel = { [weak self] in self?.escape() ?? false }
        let title = FormKit.label(L10n.newMessagePaneTitle(), font: FabricFont.font(.headerTitle), ink: .nameText)
        let to = FormKit.label(L10n.newMessageTo(), font: FormKit.metaFont, ink: .metaText)
        to.setAccessibilityElement(false)
        let edge = FormSurfaceView(fill: .hairline, edge: nil, radius: 0)
        for view in [title, to, field, edge, notice, startButton, picker.panel] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            pane.addSubview(view)
        }
        field.input.setVoiceOverLabel(L10n.newMessageToLabel())
        field.onReturn = { [weak self] in self?.start() }
        field.onEscape = { [weak self] in self?.escape() ?? false }
        picker.onTokensChange = { [weak self] _ in self?.notice.stringValue = "" }
        notice.isHidden = true
        startButton.target = self
        startButton.action = #selector(startPressed(_:))
        startButton.setVoiceOverLabel(L10n.newMessageStartChat())
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 20),
            title.trailingAnchor.constraint(lessThanOrEqualTo: pane.trailingAnchor, constant: -20),
            title.centerYAnchor.constraint(equalTo: pane.topAnchor, constant: Self.titleRowHeight / 2),
            to.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 20),
            to.centerYAnchor.constraint(equalTo: pane.topAnchor, constant: Self.titleRowHeight + Self.toRowHeight / 2),
            field.leadingAnchor.constraint(equalTo: to.trailingAnchor, constant: 8),
            field.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -20),
            field.topAnchor.constraint(equalTo: pane.topAnchor, constant: Self.titleRowHeight + 1),
            edge.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 1),
            edge.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
            edge.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
            edge.heightAnchor.constraint(equalToConstant: 1),
            notice.topAnchor.constraint(equalTo: edge.bottomAnchor, constant: 12),
            notice.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 20),
            notice.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -20),
            picker.panel.leadingAnchor.constraint(equalTo: field.leadingAnchor),
            picker.panel.topAnchor.constraint(equalTo: edge.bottomAnchor, constant: PeopleSuggestionsView.attachGap),
            picker.panel.widthAnchor.constraint(equalToConstant: Self.suggestionsWidth - 2 * PeopleSuggestionsView.overhang),
            startButton.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -20),
            startButton.bottomAnchor.constraint(equalTo: pane.bottomAnchor, constant: -20),
        ])
        pane.setAccessibilityElement(true)
        pane.setAccessibilityRole(.group)
        pane.setAccessibilityLabel(L10n.newMessagePaneTitle())
        view = pane
        if let group {
            follower = FormFollower(host: pane) { [weak self] in self?.show(group.state) }
            pane.onUpdateConstraints = { [weak self] in self?.follower?.update() }
            pane.needsUpdateConstraints = true
        }
    }

    /// Puts the cursor in the To field.
    package func focus() {
        FormKit.window(of: view)?.makeFirstResponder(field.input)
    }

    /// Start Chat.
    @objc private func startPressed(_ sender: Any?) {
        start()
    }

    /// Starts the conversation with the chosen people: text still typed becomes chips first, so a typed Matrix ID is
    /// never dropped; nobody chosen, or a grey chip that finds no one, says so under the To row and starts nothing.
    package func start() {
        if case .editing = group?.state ?? .editing([], nil) {} else {
            return
        }
        picker.commitTyped()
        let tokens = field.tokens
        guard !tokens.isEmpty else {
            say(L10n.newMessageNobodyChosen())
            return
        }
        guard !tokens.contains(where: \.isUnknown) else {
            say(L10n.newMessageUnknownChosen())
            return
        }
        let people = tokens.compactMap(\.user)
        if people.count == 1, let person = people.first {
            onRequest?(.directChat(person))
            return
        }
        group?.create(name: "", topic: "", visibility: .privateRoom, encrypted: true, address: "", invitees: people.map(\.rawValue).joined(separator: ", "), isSpace: false)
    }

    /// Escape: the open suggestions close first; otherwise the pane asks to close. Answers whether Escape was used.
    private func escape() -> Bool {
        if !picker.panel.isHidden {
            picker.hideSuggestions()
            return true
        }
        onRequest?(.cancel)
        return true
    }

    /// Shows `text` under the To row.
    private func say(_ text: String) {
        notice.stringValue = text
        notice.isHidden = text.isEmpty
    }

    /// Draws the group's creation: Start Chat disabled while it runs, the failure under the To row, the created group
    /// handed to the window.
    private func show(_ state: CreateRoomState) {
        switch state {
        case .editing(let problems, let failure):
            startButton.isEnabled = true
            if let failure {
                say(RoomAdminCopy.failure(failure))
            } else if let problem = problems.first {
                say(RoomCopy.problem(problem))
            }
        case .creating:
            startButton.isEnabled = false
            say("")
        case .created(let room):
            onRequest?(.groupCreated(room))
        case .timedOut:
            startButton.isEnabled = true
            say(RoomCopy.timedOut)
        }
    }
}

/// The pane's view: flipped, its constraint pass applying the group's state, Escape reaching the pane from anywhere in
/// it.
private final class NewMessagePaneView: FormSurfaceView {
    /// Called in each constraint pass.
    var onUpdateConstraints: (() -> Void)?
    /// Called on Escape; answers whether it was used.
    var onCancel: (() -> Bool)?

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// Lets the pane apply the group's state first.
    override func updateConstraints() {
        onUpdateConstraints?()
        super.updateConstraints()
    }

    /// Escape on Start Chat or the pane.
    override func cancelOperation(_ sender: Any?) {
        if onCancel?() != true {
            super.cancelOperation(sender)
        }
    }
}
