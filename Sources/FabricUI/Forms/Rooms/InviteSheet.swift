package import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricStrings

/// What Add People's title names (DESIGN.md 3.17.3): the room's name with its join-rule glyph, or a space's name with
/// none.
nonisolated package struct InviteTitle: Sendable, Equatable {
    /// The room's or space's name.
    package let name: String
    /// The join-rule glyph, nil for a space.
    package let glyph: SymbolName?

    /// A title of its parts.
    package init(name: String, glyph: SymbolName?) {
        self.name = name
        self.glyph = glyph
    }
}

/// Add People as a sheet in Slack's "Add people" anatomy (DESIGN.md 3.17.3, `channel-management/015`, `016`): 520 pt,
/// the title "Add People to" with the room's glyph and name, the people token field in its bordered box with the
/// suggestions under it, Cancel and Add (disabled while no one is chosen); after Add, one 44 pt result row per person
/// and Done alone.
///
/// ```swift
/// let sheet = InviteSheetController(model: model, title: InviteTitle(name: "Design Review", glyph: .lock)) { close() }
/// ```
package final class InviteSheetController: FormSheetController {
    /// The model that invites.
    package let model: InviteModel
    /// What the title names.
    package let roomTitle: InviteTitle?
    /// The account's server, named while its user directory is read.
    package let server: String
    /// Closes the sheet.
    private let close: () -> Void
    /// The account's photo source for the suggestions and chips.
    private let photos: (any SuggestionPhotos)?
    /// The account's avatar source for the result rows.
    private weak var avatars: (any RoomAvatarImages)?
    /// The chips chosen.
    package private(set) var chosen: [PersonToken] = []
    /// The picker of the people field.
    package private(set) var picker: PeoplePicker?
    /// The field's box.
    private var box: PeopleFieldBox?
    /// The Add button.
    private var addButton: FormButton?
    /// The guest hints under the field.
    private var hints: NSStackView?
    /// Follows the model.
    private var follower: FormFollower?
    /// The state last drawn.
    private var drawn: InviteState?

    /// The sheet over `model`, titled with `title`, naming `server` while its directory is read, closed by `close`.
    package init(
        model: InviteModel, title: InviteTitle?, server: String = "", photos: (any SuggestionPhotos)? = nil,
        avatars: (any RoomAvatarImages)? = nil, close: @escaping () -> Void
    ) {
        self.model = model
        roomTitle = title
        self.server = server
        self.photos = photos
        self.avatars = avatars
        self.close = close
        super.init()
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Follows the model.
    override package func viewDidLoad() {
        super.viewDidLoad()
        onCancel = { [weak self] in self?.close() }
        follower = FormFollower(host: view) { [weak self] in
            guard let self else {
                return
            }
            self.draw(self.model.state)
        }
        draw(model.state)
    }

    /// Applies the model's state in the constraint pass.
    override package func updateViewConstraints() {
        follower?.update()
        super.updateViewConstraints()
    }

    /// Draws `state`: the field while editing, the result rows once inviting.
    private func draw(_ state: InviteState) {
        guard state != drawn else {
            return
        }
        drawn = state
        switch state {
        case .editing(let problems):
            showEditing(problem: problems.first)
        case .inviting(let done, let remaining):
            showResults(done, remaining: remaining)
        case .finished(let results):
            showResults(results, remaining: 0)
        }
    }

    /// The title row: "Add People to", the glyph and the name, all in 22 pt Bold.
    private func titleParts() -> [NSView] {
        let font = FabricFont.font(.sheetTitle)
        guard let roomTitle else {
            return [FormKit.label(FormsCopy.addPeople, font: font, ink: .nameText)]
        }
        var parts: [NSView] = [FormKit.label(FormsCopy.addPeopleTo, font: font, ink: .nameText)]
        if let glyph = roomTitle.glyph {
            // The join rule's glyph is drawn, not read: the name after it says which room.
            let mark = FormKit.symbol(glyph == .lock ? .lockFill : glyph, size: 18, weight: .bold, ink: .bodyText)
            mark.hideFromVoiceOver()
            parts.append(mark)
        }
        parts.append(FormKit.label(roomTitle.name, font: font, ink: .nameText))
        return parts
    }

    /// The field with the chips kept and Add; the title's close button and Escape cancel, as Slack's dialog has no Cancel.
    private func showEditing(problem: InviteProblem?) {
        let box = PeopleFieldBox(placeholder: FormsCopy.peoplePlaceholder)
        box.tokens.setTokens(chosen)
        let picker = PeoplePicker(box: box, people: model.suggestions, server: server, photos: photos)
        picker.acceptsEmail = { [weak self] in self?.model.addresses != nil }
        picker.onTokensChange = { [weak self] tokens in self?.chosenChanged(tokens) }
        box.tokens.onReturn = { [weak self] in self?.add() }
        self.picker = picker
        self.box = box
        let hints = FormKit.column([], spacing: 4)
        self.hints = hints
        let add = FormKit.dialogButton(FormsCopy.add, style: .green)
        add.refusesFirstClick = true
        add.target = self
        add.action = #selector(addPressed)
        add.keyEquivalent = "\r"
        addButton = add
        let notice = problem.map { FormWeatherLine(RoomCopy.problem($0)) }
        let sheet = FormSheetView(
            width: 520, title: roomTitle.map { "\(FormsCopy.addPeopleTo) \($0.name)" } ?? FormsCopy.addPeople, titleParts: titleParts(),
            body: [box, picker.panel, hints], spacing: 8, buttons: [add], notice: notice, titleGap: FormKit.addPeopleTitleGap)
        show(sheet, firstResponder: box.tokens.input)
        chosenChanged(chosen)
    }

    /// One result row per person, and Done.
    private func showResults(_ results: [InviteResult], remaining: Int) {
        picker = nil
        box = nil
        var rows: [NSView] = results.map { result in
            InviteResultRow(
                result, name: result.invitee.user.flatMap(name(of:)), hint: result.invitee.user.map(model.hints.hint(for:)) ?? .none, target: self,
                retry: #selector(retryPressed), photo: photo(of: result.invitee), avatars: avatars, room: model.room)
        }
        for invitee in model.invitees.dropFirst(results.count).prefix(remaining) {
            rows.append(InviteResultRow(pending: invitee, name: invitee.user.flatMap(name(of:)), photo: photo(of: invitee), avatars: avatars, room: model.room))
        }
        let done = FormKit.dialogButton(FormsCopy.done, style: .green)
        done.target = self
        done.action = #selector(cancelPressed)
        done.keyEquivalent = "\r"
        done.isEnabled = remaining == 0
        let sheet = FormSheetView(
            width: 520, title: roomTitle.map { "\(FormsCopy.addPeopleTo) \($0.name)" } ?? FormsCopy.addPeople, titleParts: titleParts(),
            body: rows, spacing: 0, buttons: [done])
        show(sheet)
    }

    /// The photo that the directory attached to the chosen chip.
    private func photo(of invitee: Invitee) -> MxcUri? {
        guard let user = invitee.user else {
            return nil
        }
        return chosen.first { $0.user == user }?.photo
    }

    /// The name a chip gave `user`, nil when no chip named them.
    private func name(of user: UserId) -> String? {
        chosen.first { $0.user == user }.flatMap { $0.name == user.rawValue ? nil : $0.name }
    }

    /// The chips changed: Add follows them, and a guest sees the hint under each person of another server.
    private func chosenChanged(_ tokens: [PersonToken]) {
        chosen = tokens
        addButton?.isEnabled = tokens.contains { $0.user != nil || $0.email != nil }
        guard let hints else {
            return
        }
        hints.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let reaching = tokens.compactMap(\.user).filter { model.hints.hint(for: $0) == .mayNotReach }
        if !reaching.isEmpty {
            hints.addArrangedSubview(FormKit.label(FormsCopy.guestInviteHint, font: FormKit.helpFont, ink: .metaText, lines: 2))
        }
    }

    /// Adds the chosen people. What is still typed in the field becomes chips first, so no one typed is dropped, and a
    /// grey chip's text goes to the model, which names it as not a Matrix ID and invites no one until it is removed.
    package func add() {
        picker?.commitTyped()
        guard chosen.contains(where: { !$0.isUnknown }) else {
            return
        }
        model.invite(chosen.map { $0.user?.rawValue ?? $0.email ?? $0.name }.joined(separator: ", "))
    }

    /// Shows `tokens` chosen and `typing` typed with `suggestions` open: what a person sees mid-choice.
    package func prefill(_ tokens: [PersonToken], typing: String = "", suggestions: [PersonSuggestion] = [], searching: Bool = false) {
        box?.tokens.setTokens(tokens)
        box?.tokens.text = typing
        box?.showEditingLook(true)
        chosenChanged(tokens)
        if !suggestions.isEmpty || searching {
            picker?.show(suggestions, searching: searching)
        }
    }

    /// Add was pressed.
    @objc private func addPressed() {
        add()
    }

    /// Cancel or Done was pressed.
    @objc private func cancelPressed() {
        close()
    }

    /// Try Again was pressed on a failed row: the failed people are invited again and everyone else keeps their row.
    @objc package func retryPressed() {
        model.retryFailed()
    }
}

/// One person's result after Add (3.17.3): 44 pt, a 28 pt avatar, the name in 14 pt Semibold and the result in 13 pt
/// `metaText` at the trailing end: Invited with a green `checkmark`, Already a member, or the failure's reason with a
/// 24 pt outlined Try Again; a guest's hint for another server under the name.
private final class InviteResultRow: NSView {
    /// A row for `result`.
    init(_ result: InviteResult, name: String?, hint: InviteHint, target: AnyObject, retry: Selector, photo: MxcUri?, avatars: (any RoomAvatarImages)?, room: RoomId) {
        super.init(frame: .zero)
        var trailing: [NSView] = []
        switch result.outcome {
        case .invited?:
            trailing = [FormKit.symbol(.checkmark, size: 11, weight: .bold, ink: .primaryGreen), FormKit.label(FormsCopy.invited, font: FormKit.metaFont, ink: .metaText)]
        case .invitedByEmail?:
            trailing = [
                FormKit.symbol(.checkmark, size: 11, weight: .bold, ink: .primaryGreen),
                FormKit.label(L10n.inviteSentByEmail(), font: FormKit.metaFont, ink: .metaText),
            ]
        case .notInvitedByEmail(let refusal)?:
            let button = FormKit.button(FormsCopy.tryAgain, style: .smallOutlined, height: 24)
            button.refusesFirstClick = true
            button.target = target
            button.action = retry
            trailing = [FormKit.label(RoomCopy.emailRefusal(refusal), font: FormKit.metaFont, ink: .metaText, lines: 2), button]
        case .alreadyMember?:
            trailing = [FormKit.label(FormsCopy.alreadyMember, font: FormKit.metaFont, ink: .metaText)]
        case .failed(let failure)?:
            let button = FormKit.button(FormsCopy.tryAgain, style: .smallOutlined, height: 24)
            button.refusesFirstClick = true
            button.target = target
            button.action = retry
            trailing = [FormKit.label(RoomAdminCopy.failure(failure), font: FormKit.metaFont, ink: .metaText), button]
        case nil:
            /* Not answered in time: the invitation is still queued and may still arrive, so nothing offers to send it
               again (one press invites once). */
            trailing = [FormKit.label(FormsCopy.inviteStillOnItsWay, font: FormKit.metaFont, ink: .metaText, lines: 2)]
        }
        build(
            invitee: result.invitee, name: name, trailing: trailing, hint: hint == .mayNotReach ? FormsCopy.guestInviteHint : nil,
            photo: photo, avatars: avatars, room: room)
    }

    /// A row for a person still being invited.
    init(pending invitee: Invitee, name: String?, photo: MxcUri?, avatars: (any RoomAvatarImages)?, room: RoomId) {
        super.init(frame: .zero)
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        build(invitee: invitee, name: name, trailing: [spinner], hint: nil, photo: photo, avatars: avatars, room: room)
    }

    /// Rows are never decoded from archives.
    required init?(coder: NSCoder) {
        nil
    }

    /// Lays the row out.
    private func build(invitee: Invitee, name: String?, trailing: [NSView], hint: String?, photo: MxcUri?, avatars: (any RoomAvatarImages)?, room: RoomId) {
        translatesAutoresizingMaskIntoConstraints = false
        let avatar: NSView
        switch invitee {
        case .user(let user):
            let view = AvatarView(side: 28, surface: .card)
            view.show(person: user, photo: photo, in: room, from: avatars)
            avatar = view
        case .email:
            avatar = FormKit.symbol(.envelope, size: 16, weight: .regular, ink: .metaText)
        }
        avatar.translatesAutoresizingMaskIntoConstraints = false
        let title = FormKit.label(name ?? invitee.text, font: FabricFont.font(size: 14, weight: .semibold, design: .standard), ink: .bodyText)
        let text = FormKit.column([title] + [hint.map { FormKit.label($0, font: FormKit.helpFont, ink: .metaText, lines: 2) }].compactMap { $0 }, spacing: 2)
        let end = FormKit.row(trailing, spacing: 4)
        if trailing.count == 2, trailing[1] is FormButton {
            end.spacing = 8
        }
        for view in [avatar, text, end] as [NSView] {
            addSubview(view)
        }
        end.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            avatar.widthAnchor.constraint(equalToConstant: 28),
            avatar.heightAnchor.constraint(equalToConstant: 28),
            avatar.leadingAnchor.constraint(equalTo: leadingAnchor),
            avatar.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.leadingAnchor.constraint(equalTo: avatar.trailingAnchor, constant: 10),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 6),
            text.trailingAnchor.constraint(lessThanOrEqualTo: end.leadingAnchor, constant: -12),
            end.trailingAnchor.constraint(equalTo: trailingAnchor),
            end.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(name ?? invitee.text)
    }
}
