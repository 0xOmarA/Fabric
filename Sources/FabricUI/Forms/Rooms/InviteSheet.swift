package import AppKit
internal import FabricComponents
internal import FabricCore
internal import FabricPresentation
internal import FabricStrings
internal import FabricTextLayout

/// What Add People's title names (DESIGN.md 3.17.3): the room's name with its join-rule glyph, or a space's name with
/// none.
nonisolated package struct InviteTitle: Sendable, Equatable {
    /// The room's or space's name.
    package let name: String
    /// The join-rule glyph, nil for a space.
    package let glyph: SymbolName?
    /// The full distinguishing address for namesakes.
    package let address: String?

    package init(name: String, glyph: SymbolName?, address: String? = nil) {
        self.name = name
        self.glyph = glyph
        self.address = address
    }

    package var heading: String {
        FormsCopy.addPeopleTo + " " + (address.map { name + " · " + $0 } ?? name)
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
    package let model: InviteModel
    package let roomTitle: InviteTitle?
    /// The account's server, named while its user directory is read.
    package let server: String
    /// Opens a page in the default browser: an account limit's Learn More in a result row (tests read what it opens).
    package var openPage: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    private let close: () -> Void
    /// The account's photo source for the suggestions and chips.
    private let photos: (any SuggestionPhotos)?
    /// The account's avatar source for the result rows.
    private weak var avatars: (any RoomAvatarImages)?
    /// The chips chosen.
    package private(set) var chosen: [PersonToken] = []
    package private(set) var picker: PeoplePicker?
    private var box: PeopleFieldBox?
    private var addButton: FormButton?
    private let selectionCount = FormKit.label("", font: FormKit.metaFont, ink: .metaText)
    /// The guest hints under the field.
    private var hints: NSStackView?
    /// Follows the model.
    private var follower: FormFollower?
    /// The state last drawn.
    private var drawn: InviteState?
    /// Keeps the result viewport and its current scroll position while answers arrive.
    private var resultViewport: AppKitFormViewport?
    /// The displayed rows, reusing the people whose current state did not change.
    private var displayed: [Invitee: DisplayedRow] = [:]
    /// Exposes result rows in submitted order to the offscreen scene.
    package var resultRows: [NSView] { resultViewport?.rows ?? [] }
    /// The footer stays in place when the rows change.
    private var doneButton: FormButton?
    /// Measures the parent's available height; tests can supply an offscreen parent.
    package var resultParentHeight: CGFloat?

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
            resultViewport = nil
            displayed = [:]
            doneButton = nil
            showEditing(problem: problems.first)
        case .inviting(let done, let remaining):
            showResults(done, remaining: remaining)
        case .finished(let results):
            showResults(results, remaining: 0)
        }
    }

    /// Keep both the action and the destination in view while choosing people and reading results.
    private func inviteSheet(viewport: AppKitFormViewport, buttons: [FormButton], notice: NSView? = nil, editing: Bool = false) -> FormSheetView {
        let destination = roomTitle.map { title -> NSView in
            let name = FormKit.label(title.name, font: FormKit.bodyFont, ink: .bodyText, lines: 3)
            name.toolTip = title.name
            var lines = [name]
            if let address = title.address {
                let line = FormKit.label(address, font: FormKit.metaFont, ink: .metaText)
                line.lineBreakMode = .byTruncatingMiddle
                line.toolTip = address
                lines.append(line)
            }
            let words = FormKit.column(lines, spacing: 2)
            guard let glyph = title.glyph else { return words }
            let mark = FormKit.symbol(glyph == .lock ? .lockFill : glyph, size: 14, weight: .semibold, ink: .metaText)
            let row = FormKit.row([FormKit.column([FormKit.gap(4), mark], spacing: 0), words], spacing: 5)
            row.alignment = .top
            return row
        }
        let sheet = FormSheetView(
            width: SheetShellSize.standard.width, title: FormsCopy.addPeople, subtitle: destination, body: [viewport],
            buttons: buttons, status: editing ? selectionCount : nil, notice: notice, titleGap: FormKit.addPeopleTitleGap,
            height: editing ? AppKitFormViewport.steppedSheetHeight : nil)
        if let roomTitle {
            sheet.titleLabel.setVoiceOverLabel(roomTitle.heading)
            destination?.hideTreeFromVoiceOver()
        }
        viewport.sheetChromeHeight = sheet.fittingSize.height
        return sheet
    }

    /// The field with the chips kept, then the footer's outlined Cancel and green Add (DESIGN 3.17.3, C-84), as the
    /// neighbouring creation sheets' footers; the title's close button and Escape cancel too.
    private func showEditing(problem: InviteProblem?) {
        let box = PeopleFieldBox(placeholder: FormsCopy.peoplePlaceholder, additionalRecipientPrompt: L10n.newMessageAddRecipientPlaceholder())
        box.tokens.setTokens(chosen)
        let picker = PeoplePicker(box: box, people: model.suggestions, server: server, photos: photos)
        picker.acceptsEmail = { [weak self] in self?.model.addresses != nil }
        picker.onTokensChange = { [weak self] tokens in self?.chosenChanged(tokens) }
        box.tokens.onReturn = { [weak self] in self?.add() }
        self.picker = picker
        self.box = box
        let hints = FormKit.column([], spacing: 4)
        self.hints = hints
        let paste = FormKit.label(L10n.invitePastePeople(), font: FormKit.helpFont, ink: .metaText, lines: 0)
        picker.panel.onContentChange = { [weak picker, weak paste] in
            guard let picker else { return }
            paste?.isHidden = !picker.panel.isHidden || !picker.field.tokens.isEmpty
        }
        let add = FormKit.dialogButton(FormsCopy.add, style: .green)
        add.refusesFirstClick = true
        add.target = self
        add.action = #selector(addPressed)
        add.keyEquivalent = "\r"
        addButton = add
        let cancel = FormKit.dialogButton(FormsCopy.cancel, style: .outlined)
        cancel.target = self
        cancel.action = #selector(cancelPressed)
        let notice = problem.map { FormWeatherLine(RoomCopy.problem($0)) }
        // Keep both the field and the actions still as each query resolves,
        // just as in the people step of room creation.
        let viewport = AppKitFormViewport(spacing: AppKitFormLayout.fieldBodyGap, sizing: .fillSheet, contents: .fields)
        let sheet = inviteSheet(viewport: viewport, buttons: [cancel, add], notice: notice, editing: true)
        viewport.show([box, picker.panel, paste, hints], parentHeight: availableParentHeight)
        show(sheet, firstResponder: box.tokens.input)
        chosenChanged(chosen)
    }

    /// One result row per person in submitted order, and a pinned Done action.
    private func showResults(_ results: [InviteResult], remaining: Int) {
        picker = nil
        box = nil
        let byInvitee = Dictionary(uniqueKeysWithValues: results.map { ($0.invitee, $0) })
        let rows = model.invitees.map { invitee in
            let state = byInvitee[invitee].map(DisplayedRow.State.result) ?? .pending(active: model.activeInvitee == invitee)
            return row(for: invitee, state: state)
        }
        if let resultViewport {
            doneButton?.isEnabled = remaining == 0
            resultViewport.show(rows, parentHeight: availableParentHeight)
            return
        }
        let done = FormKit.dialogButton(FormsCopy.done, style: .green)
        done.target = self
        done.action = #selector(cancelPressed)
        done.keyEquivalent = "\r"
        done.isEnabled = remaining == 0
        doneButton = done
        let viewport = AppKitFormViewport()
        let sheet = inviteSheet(viewport: viewport, buttons: [done])
        viewport.show(rows, parentHeight: availableParentHeight)
        resultViewport = viewport
        show(sheet)
    }

    /// Uses the same view again when a different person's result arrives.
    private func row(for invitee: Invitee, state: DisplayedRow.State) -> InviteResultRow {
        if let existing = displayed[invitee], state == existing.state { return existing.view }
        let token = invitee.user.flatMap { user in chosen.first { $0.user == user } }
        let name = token.flatMap { $0.name == invitee.text ? nil : $0.name }
        let avatar = token?.photo
        let row: InviteResultRow
        switch state {
        case .result(let result):
            let model = model
            row = InviteResultRow(
                result, name: name, hint: invitee.user.map(model.hints.hint(for:)) ?? .none, photo: avatar, avatars: avatars, room: model.room,
                server: server, openPage: { [weak self] page in self?.openPage(page) }
            ) { model.retryFailed(invitee) }
        case .pending(let active):
            row = InviteResultRow(pending: invitee, active: active, name: name, photo: avatar, avatars: avatars, room: model.room)
        }
        if let name, let user = invitee.user, token?.distinguishesPerson == true || chosen.contains(where: {
            $0.user != nil && $0.user != user && DisplayNames.key($0.name) == DisplayNames.key(name)
        }) {
            row.setAccessibilityLabel(L10n.peopleSuggestionSpoken(name: UserText(name), userID: user.rawValue))
        }
        displayed[invitee] = DisplayedRow(state: state, view: row)
        return row
    }

    /// The display facts held with the native row.
    private struct DisplayedRow {
        /// The invitation's status in its own row.
        enum State: Equatable {
            /// A person queued or currently being invited.
            case pending(active: Bool)
            /// The invitation has an answer.
            case result(InviteResult)
        }
        /// The facts drawn by this view.
        let state: State
        /// The retained AppKit row.
        let view: InviteResultRow
    }

    /// Refits the result body as its content or parent changes height.
    override package func viewDidLayout() {
        resultViewport?.fit(inParent: availableParentHeight)
        super.viewDidLayout()
    }

    /// Uses the attached parent when available, including when this form is stacked on another sheet.
    private var availableParentHeight: CGFloat {
        resultParentHeight ?? hostWindow?.sheetParent?.contentLayoutRect.height ?? AppKitFormViewport.defaultParentHeight
    }

    /// The chips changed: Add follows them, and a guest sees the hint under each person of another server.
    private func chosenChanged(_ tokens: [PersonToken]) {
        chosen = tokens
        selectionCount.stringValue = tokens.isEmpty ? "" : L10n.activityFeedSelected(count: tokens.count)
        picker?.panel.onContentChange?()
        addButton?.isEnabled = model.mayInvite && !tokens.isEmpty && !tokens.contains(where: \.isUnknown)
        guard let hints else {
            return
        }
        hints.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if let problem = picker?.invalidRecipient(tokens) {
            hints.addArrangedSubview(FormKit.label(problem, font: FormKit.helpFont, ink: .inputError, lines: 0))
        }
        let reaching = tokens.compactMap(\.user).filter { model.hints.hint(for: $0) == .mayNotReach }
        if !reaching.isEmpty {
            hints.addArrangedSubview(FormKit.label(FormsCopy.guestInviteHint, font: FormKit.helpFont, ink: .metaText, lines: 2))
        }
    }

    /// Adds the chosen people. What is still typed in the field becomes chips first, so no one typed is dropped, and a
    /// grey chip's text goes to the model, which names it as not a Matrix ID and invites no one until it is removed.
    package func add() {
        picker?.commitTyped()
        guard model.mayInvite, !chosen.isEmpty, !chosen.contains(where: \.isUnknown) else {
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


}

/// One person's result after Add (3.17.3): 44 pt, a 28 pt avatar, the name in 14 pt Semibold and the result in 13 pt
/// `metaText` at the trailing end: Invited with a green `checkmark`, Already a member, or the failure's reason with a
/// 24 pt outlined Try Again; a guest's hint for another server under the name.
private final class InviteResultRow: ProgrammaticView {
    /// Retries the single person this row represents.
    private let retry: (() -> Void)?
    /// The page of the account limit this row's invitation was refused for, which Learn More opens.
    private var limitPage: URL?
    /// Opens `limitPage`.
    private var openPage: ((URL) -> Void)?

    /// A row for `result`; an account limit names `server`, the account's, and offers Learn More through `openPage` when
    /// the server gave its page (DESIGN 3.21.3).
    init(_ result: InviteResult, name: String?, hint: InviteHint, photo: MxcUri?, avatars: (any RoomAvatarImages)?, room: RoomId,
         server: String, openPage: @escaping (URL) -> Void, retry: @escaping () -> Void) {
        self.retry = retry
        self.openPage = openPage
        super.init(frame: .zero)
        var trailing: [NSView] = []
        var explanation: String?
        switch result.outcome {
        case .invited?:
            trailing = [FormKit.symbol(.checkmark, size: 11, weight: .bold, ink: .primaryGreen), FormKit.label(FormsCopy.invited, font: FormKit.metaFont, ink: .metaText)]
        case .invitedByEmail?:
            trailing = [
                FormKit.symbol(.checkmark, size: 11, weight: .bold, ink: .primaryGreen),
                FormKit.label(L10n.inviteSentByEmail(), font: FormKit.metaFont, ink: .metaText),
            ]
        case .notInvitedByEmail(let refusal)?:
            let button = FormKit.button(FormsCopy.tryAgain, style: .smallOutlined, height: InviteResultRowLayout.retryHeight)
            button.refusesFirstClick = true
            button.target = self
            button.action = #selector(retryRow)
            explanation = RoomCopy.emailRefusal(refusal)
            trailing = [button]
        case .alreadyMember?:
            trailing = [FormKit.label(FormsCopy.alreadyMember, font: FormKit.metaFont, ink: .metaText)]
        case .failed(let failure)? where RoomAdminCopy.accountLimit(failure, server: server) != nil:
            // An account limit would be met again: its line alone, naming the server, no Try Again (DESIGN 3.21.3, C-303).
            let limit = RoomAdminCopy.accountLimit(failure, server: server) ?? RoomAdminCopy.failure(failure)
            explanation = limit
            limitPage = RoomAdminCopy.limitPage(failure)
            if limitPage != nil {
                let button = FormKit.button(FormsCopy.learnMore, style: .smallOutlined, height: InviteResultRowLayout.retryHeight)
                button.target = self
                button.action = #selector(learnMorePressed)
                trailing.append(button)
            }
        case .failed(let failure)?:
            let button = FormKit.button(FormsCopy.tryAgain, style: .smallOutlined, height: InviteResultRowLayout.retryHeight)
            button.refusesFirstClick = true
            button.target = self
            button.action = #selector(retryRow)
            explanation = RoomAdminCopy.failure(failure)
            trailing = [button]
        case nil:
            /* Not answered in time: the invitation is still queued and may still arrive, so nothing offers to send it
               again (one press invites once). */
            explanation = FormsCopy.inviteStillOnItsWay
        }
        build(
            invitee: result.invitee, name: name, trailing: trailing, explanation: explanation, hint: hint == .mayNotReach ? FormsCopy.guestInviteHint : nil,
            photo: photo, avatars: avatars, room: room)
    }

    /// A row identifies an active invitation and separates it from the queued invitations.
    init(pending invitee: Invitee, active: Bool, name: String?, photo: MxcUri?, avatars: (any RoomAvatarImages)?, room: RoomId) {
        retry = nil
        super.init(frame: .zero)
        let word = FormKit.label(active ? FormsCopy.invitingPerson : FormsCopy.invitationQueued, font: FormKit.metaFont, ink: .metaText)
        var trailing: [NSView] = [word]
        if active {
            let indicator = SlackSpinnerView(side: InviteResultRowLayout.progressSize)
            indicator.translatesAutoresizingMaskIntoConstraints = false
            trailing.insert(indicator, at: 0)
        }
        build(invitee: invitee, name: name, trailing: trailing, hint: nil, photo: photo, avatars: avatars, room: room)
    }

    /// Retries the action for this row's person only.
    @objc private func retryRow() { retry?() }

    /// Learn More: the account limit's page.
    @objc private func learnMorePressed() {
        if let limitPage { openPage?(limitPage) }
    }

    /// Lays the row out.
    private func build(invitee: Invitee, name: String?, trailing: [NSView], explanation: String? = nil, hint: String?, photo: MxcUri?, avatars: (any RoomAvatarImages)?, room: RoomId) {
        translatesAutoresizingMaskIntoConstraints = false
        let avatar: NSView
        switch invitee {
        case .user(let user):
            let view = AvatarView(side: InviteResultRowLayout.pictureSide, surface: .card)
            view.show(person: user, photo: photo, in: room, from: avatars)
            avatar = view
        case .email:
            avatar = FormKit.symbol(.envelope, size: 16, weight: .regular, ink: .metaText)
        }
        avatar.translatesAutoresizingMaskIntoConstraints = false
        let title = FormKit.label(name ?? invitee.text, font: FabricFont.font(size: InviteResultRowLayout.nameSize, weight: .semibold, design: .standard), ink: .bodyText)
        title.toolTip = name ?? invitee.text
        if name == nil { title.lineBreakMode = .byTruncatingMiddle }
        let identity = name.flatMap { $0 == invitee.text ? nil : invitee.text }
        let canonical = identity.map { FormKit.label($0, font: FormKit.metaFont, ink: .metaText, lines: 0) }
        canonical?.lineBreakMode = .byCharWrapping
        let notes = [explanation, hint].compactMap { $0 }.map { FormKit.label($0, font: FormKit.helpFont, ink: .metaText, lines: 0) }
        let text = FormKit.column([title] + [canonical].compactMap { $0 } + notes, spacing: InviteResultRowLayout.hintGap)
        // The stack alone has no intrinsic width. Keep its actual status
        // and retry control legible even beside a very long Matrix ID.
        for control in trailing {
            control.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        let end = FormKit.row(trailing, spacing: InviteResultRowLayout.statusGap)
        InviteResultRowLayout.install(in: self, picture: avatar, text: text, status: end)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(name ?? invitee.text)
    }
}
