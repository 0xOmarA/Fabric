package import AppKit
internal import FabricAPI
internal import FabricComponents
package import FabricCore
internal import FabricPresentation
internal import FabricSync

/// Where New Group or Room was opened, and for whom (DESIGN.md 3.17.2): the space in the list's scope, if any, whether
/// the account is a guest, and the account's server, which a public room's address and the people search name.
nonisolated package struct NewRoomContext: Sendable, Equatable {
    /// The space the list's scope shows, with its name.
    package let space: ScopeSpace?
    /// Whether the account is a guest.
    package let isGuest: Bool
    /// Whether the sheet makes a space (Create Space).
    package let isSpace: Bool
    /// The account's server ("example.org"), empty when not known.
    package let server: String

    /// A context of its parts.
    package init(space: ScopeSpace? = nil, isGuest: Bool = false, isSpace: Bool = false, server: String = "") {
        self.space = space
        self.isGuest = isGuest
        self.isSpace = isSpace
        self.server = server
    }
}

/// A space the list's scope shows.
nonisolated package struct ScopeSpace: Sendable, Equatable {
    /// The space.
    package let id: RoomId
    /// Its name.
    package let name: String
    /// Whether the account may add rooms to it (`m.space.child` at the space's level): only then does step 2 offer
    /// the Add to the space switch (3.17.2).
    package let mayAddRooms: Bool

    /// A space of its parts.
    package init(id: RoomId, name: String, mayAddRooms: Bool) {
        self.id = id
        self.name = name
        self.mayAddRooms = mayAddRooms
    }
}

/// What the sheet holds while the person moves between its steps; Back keeps all of it.
nonisolated package struct NewRoomDraft: Sendable, Equatable {
    /// The name.
    package var name = ""
    /// The topic.
    package var topic = ""
    /// The chosen join rule.
    package var rule = FormJoinRule.invite
    /// Whether messages are encrypted.
    package var encrypted = true
    /// Whether the new room joins the scope's space (on by default where the switch is offered).
    package var addToSpace = false
    /// The chosen people.
    package var people: [PersonToken] = []
    /// The address local part a person typed for a public room; nil while it follows the name (`address(for:)`).
    package var typedAddress: String?

    /// An empty draft.
    package init() {}

    /// The address local part a public room is created with: the one typed, else the name's letters and digits.
    package var address: String {
        typedAddress ?? CreateRoomSheetController.address(for: name)
    }
}

/// New Group or Room (and Create Space) as a stepped sheet in Slack's create-modal anatomy (DESIGN.md 3.17.2,
/// `channel-management/005`, `006`): the same fitted width and height on each step; Step 1 Name and Topic, Step 2 Who can
/// join with the encryption switch and the space switch, Step 3 People. Return presses the step's primary button and
/// Escape or the close × closes it, sending nothing. Anyone adds the address field to step 2, filled from the name, and
/// an address the server refuses brings the person back to it.
///
/// ```swift
/// let sheet = CreateRoomSheetController(model: model, context: NewRoomContext(space: scope), people: suggestions)
/// window.contentViewController = sheet
/// ```
package final class CreateRoomSheetController: FormSheetController {
    /// The model that creates the room.
    package let model: CreateRoomModel
    /// Where the sheet was opened.
    package let context: NewRoomContext
    /// The step shown, 1 to 3.
    package private(set) var stepShown = 1
    /// What was entered.
    package private(set) var draft = NewRoomDraft()
    /// The people search behind step 3's suggestions; nil: only typed Matrix IDs.
    private let people: PeopleSuggestionsModel?
    /// Whether step 3 suggests people from a people search (tests and diagnostics).
    package var suggestsPeople: Bool {
        people != nil
    }
    /// The people field's picker on step 3.
    package private(set) var picker: PeoplePicker?
    /// Step 3's People box, built once and moved into every later step 3: a step drawn again (a state the model moved
    /// to, the co-creator line) keeps the field a person or an assistive application is typing in, with what it holds,
    /// and the field Create reads is the only one there is.
    private var peopleBox: PeopleFieldBox?
    /// The address field on step 2, while Anyone is chosen.
    package private(set) var addressBox: FormTextBox?
    /// The full address under the address field.
    private var addressLine: NSTextField?
    /// What is wrong with the address, shown under its field once Next found it.
    private var addressProblem: CreateRoomProblem?
    /// The name field on step 1.
    package private(set) var nameBox: FormTextBox?
    /// The topic field on step 1.
    private var topicBox: FormTextBox?
    /// Follows the model.
    private var follower: FormFollower?
    /// The state last drawn.
    private var drawn: CreateRoomState?
    /// Closes the sheet's window when it is cancelled (the window's owner, which also closes it once the room is
    /// created and shown), or nil to close it directly.
    private let close: (() -> Void)?
    /// The account's photo source for the People step's suggestions and chips.
    private let photos: (any SuggestionPhotos)?

    /// The sheet over `model`, opened in `context`, suggesting `people` on step 3, closed by `close` (nil: it closes its
    /// own window).
    package init(
        model: CreateRoomModel, context: NewRoomContext = NewRoomContext(), people: PeopleSuggestionsModel? = nil,
        photos: (any SuggestionPhotos)? = nil, close: (() -> Void)? = nil
    ) {
        self.model = model
        self.context = context
        self.people = people
        self.photos = photos
        self.close = close
        super.init()
        draft = Self.openingDraft(context: context, offer: model.offer)
    }

    /// What the sheet holds when it opens in `context`: the rule `preselectedRule` gives, and the space switch on where
    /// it is offered.
    package static func openingDraft(context: NewRoomContext, offer: RoomCreationOffer) -> NewRoomDraft {
        var draft = NewRoomDraft()
        draft.rule = preselectedRule(context: context, offer: offer)
        draft.addToSpace = context.space?.mayAddRooms == true
        return draft
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The join rules the sheet offers, in the list's order: Only Invited People and Anyone always; People in the
    /// scope's space where the server's room versions offer restricted joins and a space is in scope.
    package static func rules(context: NewRoomContext, offer: RoomCreationOffer) -> [FormJoinRule] {
        var rules: [FormJoinRule] = [.invite]
        if context.space != nil, offer.spaceMembers == .offered {
            rules.append(.restricted)
        }
        rules.append(.public)
        return rules
    }

    /// The rule chosen when the sheet opens: People in the scope's space where it is offered, else Only Invited People.
    package static func preselectedRule(context: NewRoomContext, offer: RoomCreationOffer) -> FormJoinRule {
        rules(context: context, offer: offer).contains(.restricted) ? .restricted : .invite
    }

    /// Shows step 1 and follows the model.
    override package func viewDidLoad() {
        super.viewDidLoad()
        follower = FormFollower(host: view) { [weak self] in
            guard let self else {
                return
            }
            self.draw(self.model.state)
        }
        onCancel = { [weak self] in self?.closeSheet() }
        showStep(1)
    }

    /// Applies the model's state in the constraint pass.
    override package func updateViewConstraints() {
        follower?.update()
        super.updateViewConstraints()
    }

    /// Shows `step` with what was entered.
    package func showStep(_ step: Int) {
        guard !creationLocked || step == stepShown else { return }
        keepFields()
        stepShown = step
        let sheet: FormSheetView
        var first: NSView?
        switch step {
        case 1:
            let built = stepOne()
            sheet = built.sheet
            first = built.first
        case 2:
            sheet = stepTwo()
            first = addressBox?.field
        default:
            let built = stepThree()
            sheet = built
            first = creationLocked ? (sheet.close.isEnabled ? sheet.close : nil) : picker?.field.input
        }
        show(sheet, firstResponder: first)
    }

    /// Draws the model's state on step 3 (creating, a refusal).
    private func draw(_ state: CreateRoomState) {
        guard state != drawn else {
            return
        }
        let first = drawn == nil
        drawn = state
        guard !first else {
            return
        }
        switch state {
        case .editing, .creating, .timedOut:
            if stepShown == 3 {
                showStep(3)
            }
        case .created:
            /* An owner closes the sheet itself once it shows the new room; without one the sheet closes its window. */
            if close == nil {
                hostWindow?.close()
            }
        }
    }

    /// Closes the sheet through its owner, or its own window.
    private func closeSheet() {
        guard model.state != .creating else { return }
        if let close {
            close()
        } else {
            hostWindow?.close()
        }
    }

    /// The step count of the footer.
    private var stepCount: Int {
        3
    }

    /// The sheet's title.
    private var sheetTitle: String {
        context.isSpace ? FormsCopy.createSpaceTitle : FormsCopy.newGroupTitle
    }

    /// The gap from the name field's edge (the stack lays out the box's surface, not its halo room) to its help line's
    /// frame: with the line's 18.5 pt pitch its first glyphs start 7.5 pt under the edge, as Slack's help line does under
    /// its name field (`channel-management/005`, 15 px at 2x).
    static let nameHelpGap = AppKitFormLayout.roomNameHelpGap

    /// Slack's help line under the name field: 13 pt in Slack's description ink (`prefsDescriptionText`, whose cores
    /// measure #464646 in light and #C6C7CC in dark in `channel-management/005`, `010`), two lines at most, 18.5 pt apart.
    static func nameHelp(_ text: String) -> NSTextField {
        let label = FormKit.label(text, font: FormKit.helpFont, ink: .prefsDescriptionText, lines: 2)
        AppKitFormLayout.applyRoomNameHelpPitch(to: label)
        return label
    }

    /// Step 1: Name over its field with Slack's help line under it, Topic over a two-line field; Next. The name field
    /// has no leading `#`: a Matrix room's name is free text, not a handle, and its address is chosen on step 2.
    private func stepOne() -> (sheet: FormSheetView, first: NSView) {
        let name = FormTextBox(text: draft.name, placeholder: context.isSpace ? FormsCopy.spaceNamePlaceholder : FormsCopy.namePlaceholder)
        let topic = FormTextBox(text: draft.topic, placeholder: FormsCopy.topicPlaceholder, lines: 2)
        name.onReturn = { [weak self] in self?.next() }
        nameBox = name
        topicBox = topic
        let next = FormKit.dialogButton(FormsCopy.next, style: .green)
        next.target = self
        next.action = #selector(nextPressed)
        next.keyEquivalent = "\r"
        let help = Self.nameHelp(context.isSpace ? FormsCopy.spaceNameHelp : FormsCopy.nameHelp)
        let body = [
            FormKit.labelled(FormsCopy.nameLabel, name, after: [help], spacing: Self.nameHelpGap), FormKit.labelled(FormsCopy.topicLabel, topic),
        ]
        let sheet = stepSheet(body: body, step: 1, buttons: [next])
        return (sheet, name.field)
    }

    /// Step 2: the name under the title, Who can join with its radio list, the encryption switch (rooms only) and the
    /// space switch under its gate; Back and Next.
    private func stepTwo() -> FormSheetView {
        let rules = Self.rules(context: context, offer: model.offer)
        let choices = rules.map { rule in
            FormChoiceRow(
                title: FormsCopy.joinRuleLabel(rule, space: context.space?.name), line: FormsCopy.joinRuleLine(rule, space: context.space?.name),
                selected: rule == draft.rule, target: self, action: #selector(rulePressed(_:)))
        }
        for (index, choice) in choices.enumerated() {
            choice.radio.tag = index
        }
        /* Slack's visibility choices sit 24 pt apart (`channel-management/006`): 4 pt under each choice's last line. */
        let list = FormChoiceList(question: FormsCopy.whoCanJoin, rows: choices, spacing: 4)
        var body: [NSView] = [FormKit.column([FormKit.label(FormsCopy.whoCanJoin, font: FormKit.fieldLabelFont, ink: .bodyText), list], spacing: 10)]
        if draft.rule.asks {
            body.append(FormKit.label(FormsCopy.requestsLine, font: FormKit.helpFont, ink: .metaText, lines: 2))
        }
        addressBox = nil
        addressLine = nil
        if draft.rule == .public {
            body.append(addressField())
        }
        if !context.isSpace {
            let encryption = FormSwitchRow(symbol: .checkmarkShield, title: FormsCopy.encryptionTitle, line: FormsCopy.encryptionLine, isOn: draft.encrypted)
            encryption.toggle.target = self
            encryption.toggle.action = #selector(encryptionToggled(_:))
            body.append(encryption)
        }
        if let space = context.space, space.mayAddRooms {
            let add = FormSwitchRow(symbol: nil, title: FormsCopy.addToSpace(space.name), line: FormsCopy.addToSpaceLine(space.name), isOn: draft.addToSpace)
            add.toggle.target = self
            add.toggle.action = #selector(addToSpaceToggled(_:))
            body.append(add)
        }
        let back = FormKit.dialogButton(FormsCopy.back, style: .outlined)
        back.target = self
        back.action = #selector(backPressed)
        let next = FormKit.dialogButton(FormsCopy.next, style: .green)
        next.target = self
        next.action = #selector(nextPressed)
        next.keyEquivalent = "\r"
        return stepSheet(body: body, spacing: 20, step: 2, buttons: [back, next], subtitle: subtitle())
    }

    /// Anyone's address ([C69]'s field): "Address" over a 36 pt field holding the local part, filled from the name until
    /// the person types one, the full address under it, and in its place what Next found wrong.
    private func addressField() -> NSView {
        let box = FormTextBox(text: draft.address, placeholder: FormsCopy.addressFieldPlaceholder)
        box.onChange = { [weak self] text in self?.addressChanged(text) }
        box.onReturn = { [weak self] in self?.next() }
        addressBox = box
        let line = FormKit.label(addressHelp, font: FormKit.helpFont, ink: .metaText, lines: 2)
        addressLine = line
        return FormKit.labelled(FormsCopy.addressLabel, box, after: [line], spacing: 6)
    }

    /// The line under the address field: what is wrong with it, else the full address.
    private var addressHelp: String {
        if let addressProblem {
            return RoomCopy.problem(addressProblem)
        }
        return FormsCopy.fullAddress(draft.address, server: context.server)
    }

    /// The person typed in the address field: the draft keeps it, the line under it follows, and a refusal of the earlier
    /// address no longer stands.
    private func addressChanged(_ text: String) {
        draft.typedAddress = text
        addressProblem = nil
        addressLine?.stringValue = addressHelp
        forgetRefusal()
    }

    /// A new address, name or rule makes what the last Create was refused for stale: the form goes back to editing
    /// without it, so step 3 never shows a refusal of an address it no longer sends.
    private func forgetRefusal() {
        if case .editing(let problems, let failure) = model.state, !problems.isEmpty || failure != nil {
            model.reset()
        }
    }

    /// Whether the submitted draft is still being followed.
    private var creationLocked: Bool {
        model.state == .creating || model.state == .timedOut
    }

    /// Shows the editable picker or the submitted recipient names with the current request status.
    private func stepThree() -> FormSheetView {
        let state = model.state
        let title = FormKit.label(FormsCopy.peopleLabel, font: FormKit.fieldLabelFont, ink: .bodyText)
        var parts: [NSView]
        if creationLocked {
            hostWindow?.makeFirstResponder(nil)
            picker?.hideSuggestions()
            parts = draft.people.map { FormKit.label($0.title, font: FormKit.inputFont, ink: .bodyText, lines: 2) }
            if parts.isEmpty {
                parts.append(FormKit.label(FormsCopy.noInviteesSubmitted, font: FormKit.helpFont, ink: .metaText))
            }
        } else {
            parts = editingPeople()
        }
        if draft.people.contains(where: \.isCoCreator) {
            parts.append(FormKit.label(FormsCopy.coCreatorsLine, font: FormKit.helpFont, ink: .metaText, lines: 2))
        }
        let field = FormKit.column([title] + parts, spacing: AppKitFormLayout.fieldBodyGap)
        field.setCustomSpacing(FormKit.labelGap, after: title)
        FormKit.fillWidth(field)
        let back = FormKit.dialogButton(FormsCopy.back, style: .outlined)
        back.target = self
        back.action = #selector(backPressed)
        back.isEnabled = !creationLocked
        let create = FormKit.dialogButton(state == .timedOut ? FormsCopy.creatingLabel : FormsCopy.create, style: .green)
        create.refusesFirstClick = true
        create.target = self
        create.action = #selector(createPressedButton)
        create.keyEquivalent = "\r"
        create.isEnabled = !creationLocked
        if state == .creating {
            AppKitFormLayout.installPendingIndicator(SlackSpinnerView(side: FormFeedbackStyle.progressSide), in: create, label: FormsCopy.creatingLabel)
        }
        let notice = notice(for: state)
        let waiting = state == .timedOut
        let body: [NSView] = waiting ? [notice, field].compactMap { $0 } : [field]
        let sheet = stepSheet(body: body, step: 3, buttons: [back, create], subtitle: subtitle(), notice: waiting ? nil : notice)
        sheet.close.isEnabled = state != .creating
        return sheet
    }

    /// Reuses the recipient field and its suggestions when the draft can be edited.
    private func editingPeople() -> [NSView] {
        let box: PeopleFieldBox
        let picker: PeoplePicker
        if let kept = peopleBox, let keptPicker = self.picker {
            box = kept
            picker = keptPicker
            box.removeFromSuperview()
            picker.panel.removeFromSuperview()
        } else {
            box = PeopleFieldBox(placeholder: FormsCopy.peoplePlaceholder)
            box.tokens.setTokens(draft.people)
            picker = PeoplePicker(box: box, people: people, server: context.server, photos: photos)
            picker.acceptsEmail = { [weak self] in self?.model.offer.emailInvitees == .offered }
            picker.onTokensChange = { [weak self] tokens in self?.peopleChanged(tokens) }
            box.tokens.onReturn = { [weak self] in self?.createPressed() }
            peopleBox = box
            self.picker = picker
        }
        box.tokens.offersCoCreator = offersCoCreators
        return [box, picker.panel]
    }

    /// Keeps the shared header and footer at their original positions while the current step scrolls as needed.
    private func stepSheet(
        body: [NSView], spacing: CGFloat = 16, step: Int, buttons: [FormButton], subtitle: NSView? = nil, notice: NSView? = nil
    ) -> FormSheetView {
        let viewport = AppKitFormViewport(spacing: spacing, sizing: .fillSheet, contents: .fields)
        viewport.show(body, parentHeight: AppKitFormViewport.defaultParentHeight)
        return FormSheetView(
            width: SheetShellSize.standard.width, title: sheetTitle, subtitle: subtitle, body: [viewport],
            step: FormsCopy.step(step, of: stepCount), buttons: buttons, notice: notice,
            height: AppKitFormViewport.steppedSheetHeight
        )
    }

    /// Whether a person chip offers Co-creator: rooms only, on a version with additional creators (3.17.2).
    private var offersCoCreators: Bool {
        !context.isSpace && model.offer.coCreators == .offered
    }

    /// The chips changed: the draft follows them, and step 3 is drawn again when the co-creator line comes or goes.
    private func peopleChanged(_ tokens: [PersonToken]) {
        guard !creationLocked else { return }
        let lineShown = draft.people.contains(where: \.isCoCreator)
        draft.people = tokens
        if stepShown == 3, lineShown != tokens.contains(where: \.isCoCreator) {
            showStep(3)
        }
    }

    /// The glyph of the chosen rule and the name, under the title from step 2 on; nil while the name is empty.
    private func subtitle() -> NSView? {
        guard !draft.name.isEmpty else {
            return nil
        }
        let glyph: SymbolName = draft.rule == .public ? .number : .lock
        return FormKit.row([FormKit.symbol(glyph, size: 11, weight: .medium, ink: .metaText), FormKit.label(draft.name, font: FormKit.metaFont, ink: .metaText)], spacing: 3)
    }

    /// The weather line for a refusal or a timeout, nil otherwise. An address the server refused (taken or not valid) or
    /// the model found wrong offers Change Address, which returns to the address field, since sending it again would be
    /// refused again.
    private func notice(for state: CreateRoomState) -> NSView? {
        switch state {
        case .editing(let problems, let failure):
            if let failure {
                if Self.refusesAddress(failure) {
                    return FormWeatherLine(RoomAdminCopy.failure(failure), buttonTitle: FormsCopy.changeAddress, target: self, action: #selector(changeAddressPressed))
                }
                return FormWeatherLine(RoomAdminCopy.failure(failure), buttonTitle: FormsCopy.tryAgain, target: self, action: #selector(createPressedButton), reach: .others)
            }
            guard let problem = problems.first else {
                return nil
            }
            if Self.isAddressProblem(problem) {
                return FormWeatherLine(RoomCopy.problem(problem), buttonTitle: FormsCopy.changeAddress, target: self, action: #selector(changeAddressPressed))
            }
            return FormWeatherLine(RoomCopy.problem(problem))
        case .timedOut:
            return FormWeatherLine(FormsCopy.creationStillOnItsWay)
        case .creating, .created:
            return nil
        }
    }

    /// Keeps the fields of the step shown in the draft; a new name, which the address follows, makes an earlier refusal
    /// stale.
    private func keepFields() {
        if stepShown == 1 {
            if let nameBox {
                if draft.name != nameBox.text {
                    forgetRefusal()
                }
                draft.name = nameBox.text
            }
            if let topicBox {
                draft.topic = topicBox.text
            }
        }
    }

    /// Whether `problem` is about the address, which Change Address fixes.
    private static func isAddressProblem(_ problem: CreateRoomProblem) -> Bool {
        switch problem {
        case .addressMissing, .addressInvalid, .addressTooLong: true
        default: false
        }
    }

    /// Whether the server refused the room's address: taken (`M_ROOM_IN_USE`) or not valid (`M_BAD_ALIAS`).
    private static func refusesAddress(_ failure: RoomAdminFailure) -> Bool {
        switch failure {
        case .connection(.refused(.roomInUse)), .connection(.refused(.badAlias)): true
        case .connection, .storage, .heldNoConnection: false
        }
    }

    /// Moves to the next step; step 2 stays while Anyone's address is missing or not valid, saying so under the field.
    package func next() {
        if stepShown == 2,
            let problem = CreateRoomModel.addressProblem(draft.rule == .public ? draft.address : "", visibility: visibility(of: draft.rule), server: context.server)
        {
            addressProblem = problem
            showStep(2)
            return
        }
        showStep(min(stepShown + 1, stepCount))
    }

    /// The visibility `rule` creates.
    private func visibility(of rule: FormJoinRule) -> RoomVisibility {
        rule == .public ? .publicRoom : .privateRoom
    }

    /// Change Address was pressed: step 2 with the address field focused.
    @objc private func changeAddressPressed() {
        showStep(2)
    }

    /// Next was pressed.
    @objc private func nextPressed() {
        next()
    }

    /// Back was pressed.
    @objc private func backPressed() {
        showStep(max(stepShown - 1, 1))
    }

    /// A rule was chosen.
    @objc private func rulePressed(_ sender: NSButton) {
        let rules = Self.rules(context: context, offer: model.offer)
        guard rules.indices.contains(sender.tag) else {
            return
        }
        if draft.rule != rules[sender.tag] {
            forgetRefusal()
        }
        draft.rule = rules[sender.tag]
        addressProblem = nil
        showStep(2)
    }

    /// The encryption switch changed.
    @objc private func encryptionToggled(_ sender: NSButton) {
        draft.encrypted = sender.state == .on
    }

    /// The space switch changed.
    @objc private func addToSpaceToggled(_ sender: NSButton) {
        draft.addToSpace = sender.state == .on
    }

    /// Create was pressed.
    @objc private func createPressedButton() {
        createPressed()
    }

    /// Creates the room from the draft; what is still typed in the people field becomes chips first, so no one typed is
    /// dropped (a grey chip's text reaches the model, which refuses it with its problem).
    package func createPressed() {
        guard !creationLocked else { return }
        if stepShown == 3 {
            picker?.commitTyped()
        }
        keepFields()
        model.create(Self.fields(of: draft, context: context))
        if model.state == .creating, stepShown == 3 {
            drawn = model.state
            showStep(3)
        }
    }

    /// The model's fields for `draft` opened in `context`: Anyone makes a public room under the draft's address (the one
    /// typed, else the name's letters and digits joined by hyphens), People in the space restricts it to the scope's
    /// space, and the space switch places it there where the account may add rooms to the space. A grey chip's text goes
    /// with the invitees, one entry between commas, so the model names it as not a Matrix ID instead of the person being
    /// dropped.
    package static func fields(of draft: NewRoomDraft, context: NewRoomContext) -> CreateRoomFields {
        let visibility: RoomVisibility = draft.rule == .public ? .publicRoom : .privateRoom
        let joining: CreationJoining =
            if draft.rule == .restricted, let space = context.space {
                .spaceMembers(space.id)
            } else {
                .byVisibility
            }
        let place: CreationPlace =
            if draft.addToSpace, let space = context.space, space.mayAddRooms {
                .inSpace(space.id)
            } else {
                .standalone
            }
        let invitees = draft.people.map { $0.user?.rawValue ?? $0.email ?? $0.name }.joined(separator: ", ")
        let coCreators = draft.people.filter(\.isCoCreator).compactMap(\.user).map(\.rawValue).joined(separator: ", ")
        return CreateRoomFields(
            name: draft.name, topic: draft.topic, visibility: visibility, encrypted: context.isSpace ? false : draft.encrypted,
            address: visibility == .publicRoom ? draft.address : "", invitees: invitees, isSpace: context.isSpace, joining: joining,
            place: place, coCreators: coCreators)
    }

    /// An address local part for `name`: lower-case letters and digits, other runs joined by one hyphen.
    nonisolated package static func address(for name: String) -> String {
        var result = ""
        var gap = false
        for character in name.lowercased() {
            if character.isLetter || character.isNumber {
                if gap, !result.isEmpty {
                    result.append("-")
                }
                result.append(character)
                gap = false
            } else {
                gap = true
            }
        }
        return result
    }

    /// Fills the sheet for a render or a test: `draft` on `step`, the field showing its editing look.
    package func prefill(_ draft: NewRoomDraft, step: Int, editing: Bool = false) {
        guard !creationLocked else { return }
        self.draft = draft
        stepShown = step
        nameBox = nil
        topicBox = nil
        peopleBox = nil
        picker = nil
        showStep(step)
        if editing {
            nameBox?.showEditingLook(true)
        }
    }
}
