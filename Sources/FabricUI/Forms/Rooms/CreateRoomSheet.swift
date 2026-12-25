package import AppKit
internal import FabricAPI
internal import FabricComponents
package import FabricCore
internal import FabricPresentation
internal import FabricSync
internal import FabricStrings
internal import FabricTextLayout

/// Where New Group or Room was opened, and for whom (DESIGN.md 3.17.2): the space in the list's scope, if any, whether
/// the account is a guest, and the account's server, which a public room's address and the people search name.
nonisolated package struct NewRoomContext: Sendable, Equatable {
    /// The space the list's scope shows, with its name.
    package let space: ScopeSpace?
    /// Joined spaces that can grant access, including spaces nested below the rail.
    package let joinedSpaces: [ScopeSpace]
    package let isGuest: Bool
    /// Whether the sheet makes a space (Create Space).
    package let isSpace: Bool
    /// The account's server ("example.org"), empty when not known.
    package let server: String

    package init(
        space: ScopeSpace? = nil, joinedSpaces: [ScopeSpace] = [], isGuest: Bool = false, isSpace: Bool = false, server: String = ""
    ) {
        self.space = space
        if let space, !joinedSpaces.contains(where: { $0.id == space.id }) {
            self.joinedSpaces = [space] + joinedSpaces
        } else {
            self.joinedSpaces = joinedSpaces
        }
        self.isGuest = isGuest
        self.isSpace = isSpace
        self.server = server
    }

    /// Show exactly which memberships grant access, even for spaces with identical names.
    func spaceTitle(_ id: RoomId) -> String {
        guard let space = joinedSpaces.first(where: { $0.id == id }) else { return id.rawValue }
        return joinedSpaces.contains { $0.id != id && $0.name == space.name } ? "\(space.name) (\(id.rawValue))" : space.name
    }

    /// Directory visibility, permission to join, placement and encryption are independent choices.
    package func review(_ spec: CreateRoomSpec) -> String {
        let who: String
        switch spec.joining {
        case .byVisibility:
            who = FormsCopy.joinRuleLine(spec.visibility == .publicRoom ? .public : .invite, space: nil)
        case .requests:
            who = FormsCopy.joinRuleLine(.knock, space: nil)
        case .spaceMembers(let rooms, let requests):
            let names = rooms.map(spaceTitle).formatted(.list(type: .or))
            who = FormsCopy.joinRuleLine(requests ? .knockRestricted : .restricted, space: names)
        }
        let invitees = spec.invitees.map(\.rawValue) + spec.emailInvitees
        let invited = invitees.isEmpty ? L10n.createRoomConfirmNobody()
            : L10n.createRoomConfirmInvitees(recipients: ListFormatter.localizedString(byJoining: invitees))
        var placement = spec.visibility == .publicRoom ? L10n.createRoomConfirmPublic() : L10n.createRoomConfirmPrivate()
        switch spec.place {
        case .inSpace(let id): placement += " " + L10n.createRoomConfirmInSpace(space: spaceTitle(id))
        case .standalone:
            if let space { placement += " " + L10n.createRoomConfirmOutsideSpace(space: spaceTitle(space.id)) }
        }
        let protection = spec.encrypted ? L10n.timelineIntroEncrypted() : L10n.timelineIntroNotEncrypted()
        return [who, invited, placement, protection].joined(separator: "\n\n")
    }
}

/// A joined space that can be selected to grant access or place a new room.
nonisolated package struct ScopeSpace: Sendable, Equatable {
    package let id: RoomId
    /// Its name.
    package let name: String
    /// The space photo, if any.
    package let photo: MxcUri?
    /// Whether the account may add rooms to it (`m.space.child` at the space's level): only then does step 2 offer
    /// the Add to the space switch (3.17.2).
    package let mayAddRooms: Bool

    package init(id: RoomId, name: String, mayAddRooms: Bool = false, photo: MxcUri? = nil) {
        self.id = id
        self.name = name
        self.mayAddRooms = mayAddRooms
        self.photo = photo
    }
}

/// What the sheet holds while the person moves between its steps; Back keeps all of it.
nonisolated package struct NewRoomDraft: Sendable, Equatable {
    /// The name.
    package var name = ""
    package var topic = ""
    /// The chosen join rule.
    package var rule = FormJoinRule.invite
    /// The ordered allow list, or nil while it follows the space in scope.
    package var allowedSpaceIDs: [RoomId]?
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
    package let model: CreateRoomModel
    /// Where the sheet was opened.
    package private(set) var context: NewRoomContext
    /// The step shown, 1 to 3.
    package private(set) var stepShown = 1
    /// What was entered.
    package private(set) var draft = NewRoomDraft()
    /// Opens a page in the default browser: an account limit's Learn More (tests read what it opens).
    package var openPage: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// The page of the account limit the shown refusal was for, which Learn More opens.
    private var limitPage: URL?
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
    /// Whether Next found a space rule with no space selected.
    private var missingAllowedSpace = false
    /// Shows the joined spaces menu. Tests can inspect it without opening a menu.
    package var showSpaceMenu: (NSMenu, NSView) -> Void = { menu, anchor in
        menu.popUp(positioning: nil, at: CGPoint(x: 0, y: anchor.bounds.height + 4), in: anchor)
    }
    /// Photos for selected spaces; the sheet releases them when they are no longer selected.
    private weak var spacePhotos: (any RoomAvatarImages)?
    /// What is wrong with the address, shown under its field once Next found it.
    private var addressProblem: CreateRoomProblem?
    /// The shown step's body, fitted to its content once laid out at the sheet's width (steps 1 and 2).
    private weak var fittedBody: AppKitFormViewport?
    /// The name field on step 1 or, if skipped, on the final step.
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
        photos: (any SuggestionPhotos)? = nil, spacePhotos: (any RoomAvatarImages)? = nil, close: (() -> Void)? = nil
    ) {
        self.model = model
        self.context = context
        self.people = people
        self.photos = photos
        self.spacePhotos = spacePhotos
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

    /// Join rules supported by this creation version and the account's joined spaces, Public first as Slack lists it.
    package static func rules(context: NewRoomContext, offer: RoomCreationOffer) -> [FormJoinRule] {
        let hasSpaces = !context.joinedSpaces.isEmpty
        let order = [FormJoinRule.public] + FormJoinRule.allCases.filter { $0 != .public }
        return order.filter { rule in
            switch rule {
            case .invite, .public: true
            case .restricted: hasSpaces && offer.spaceMembers == .offered
            case .knock: offer.requests == .offered
            case .knockRestricted: hasSpaces && offer.spaceMembersOrRequests == .offered
            }
        }
    }

    /// The scope's membership rule is preselected only where the sheet opened in a space.
    package static func preselectedRule(context: NewRoomContext, offer: RoomCreationOffer) -> FormJoinRule {
        context.space != nil && rules(context: context, offer: offer).contains(.restricted) ? .restricted : .invite
    }

    /// The chosen spaces in allow-list order. A caller cannot send a room outside this sheet's joined-space snapshot.
    package static func allowedSpaces(in draft: NewRoomDraft, context: NewRoomContext) -> [ScopeSpace] {
        let ids = draft.allowedSpaceIDs ?? [context.space?.id].compactMap { $0 }
        return ids.compactMap { id in context.joinedSpaces.first { $0.id == id } }
    }

    /// Supplies the account's joined-space snapshot when it is ready, preserving the current draft and step.
    package func updateJoinedSpaces(_ spaces: [ScopeSpace]) {
        let updated = NewRoomContext(
            space: context.space, joinedSpaces: spaces, isGuest: context.isGuest, isSpace: context.isSpace, server: context.server)
        guard updated != context else { return }
        context = updated
        if stepShown == 2 {
            showStep(2)
        }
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
        nameBox = nil
        topicBox = nil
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
        fittedBody?.fitLaidOut(inParent: AppKitFormViewport.defaultParentHeight)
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

    private var sheetTitle: String {
        context.isSpace ? FormsCopy.createSpaceTitle : FormsCopy.newGroupTitle
    }

    /// The gap from the name field's edge to its help line, as Slack's `c-hint` under its field.
    static let nameHelpGap = AppKitFormLayout.roomNameHelpGap

    /// Slack's help line under the name field, in its hint ink and line pitch, two lines at most.
    static func nameHelp(_ text: String) -> NSTextField {
        let label = FormKit.label(text, font: FormKit.helpFont, ink: .dialogHint, lines: 2)
        AppKitFormLayout.applyRoomNameHelpPitch(to: label)
        return label
    }

    /// The gap from a field label's frame to its field, as Slack's label line, padding and margin leave it.
    static let labelFieldGap: CGFloat = 18
    /// The gap between one labelled field's last line and the next label, as Slack's field margin leaves it.
    static let sectionGap: CGFloat = 22
    /// The body's offset from the header's foot: the label's half-leading less the viewport's halo room.
    static let bodyOffset: CGFloat = -2
    /// The room under the body: Slack's section margin less the viewport's halo room.
    static let bodyTail: CGFloat = 16
    /// The gap from the join rule question to its first rule, as Slack's legend line and margin leave it.
    static let questionGap: CGFloat = 7
    /// The gap between join rules' frames that leaves Slack's gap between radio rows' line boxes.
    static let ruleGap: CGFloat = 2
    /// The name field's hash, at Slack's icon size.
    static let prefixSide: CGFloat = 18
    /// The subtitle's glyph, at Slack's inline icon size.
    static let subtitleGlyphSide: CGFloat = 13

    /// A label over `field` with an optional `help` line under it, in Slack's dialog pitch.
    static func dialogField(_ title: String, _ field: FormTextBox, help: NSTextField? = nil) -> NSStackView {
        let stack = FormKit.labelled(title, field, after: [help].compactMap { $0 }, spacing: nameHelpGap)
        stack.setCustomSpacing(labelFieldGap, after: stack.arrangedSubviews[0])
        return stack
    }

    /// The longest name Slack takes, which the name field counts down from: Matrix sets no limit of its own.
    static let nameLimit = 80

    /// Step 1: Name (a room's led by its hash) with Slack's help line, Topic, and Next.
    private func stepOne() -> (sheet: FormSheetView, first: NSView) {
        let prefix = context.isSpace ? nil : IconOutline.hashLarge.image(side: Self.prefixSide)
        let name = FormTextBox(
            dialogText: draft.name, placeholder: context.isSpace ? FormsCopy.spaceNamePlaceholder : FormsCopy.namePlaceholder, prefix: prefix)
        let topic = FormTextBox(dialogText: draft.topic, placeholder: FormsCopy.topicPlaceholder)
        name.onReturn = { [weak self] in self?.next() }
        name.showRemaining(of: Self.nameLimit)
        nameBox = name
        topicBox = topic
        let next = FormKit.dialogButton(FormsCopy.next, style: .green)
        next.target = self
        next.action = #selector(nextPressed)
        next.keyEquivalent = "\r"
        let help = Self.nameHelp(context.isSpace ? FormsCopy.spaceNameHelp : FormsCopy.nameHelp)
        let body = [Self.dialogField(FormsCopy.nameLabel, name, help: help), Self.dialogField(FormsCopy.topicLabel, topic)]
        let sheet = stepSheet(body: body, spacing: Self.sectionGap, step: 1, buttons: [next])
        return (sheet, name.field)
    }

    /// Step 2: the name under the title, Who can join with its radio list, the encryption switch (rooms only) and the
    /// space switch under its gate; Back and Next.
    private func stepTwo() -> FormSheetView {
        var body: [NSView] = [joinRuleGroup()]
        if draft.rule.asks {
            body.append(FormKit.label(FormsCopy.requestsLine, font: FormKit.helpFont, ink: .metaText, lines: 2))
        }
        if let space = context.space, model.offer.spaceMembers == .notOffered {
            body.append(FormKit.label(FormsCopy.spaceRuleUnavailable(context.server, space: space.name), font: FormKit.helpFont, ink: .metaText, lines: 2))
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
        } else if let space = context.space, !context.isSpace {
            body.append(FormKit.label(FormsCopy.outsideSpace(space.name), font: FormKit.helpFont, ink: .metaText, lines: 0))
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

    /// C69's radio group, with the selected rule's allow list underneath its description.
    private func joinRuleGroup() -> NSView {
        let spaces = Self.allowedSpaces(in: draft, context: context)
        let choices = Self.rules(context: context, offer: model.offer).enumerated().map { index, rule in
            let row = FormChoiceRow(
                title: FormsCopy.joinRuleLabel(rule, space: FormsCopy.allowedSpaces(spaces.map(\.name))),
                line: FormsCopy.joinRuleLine(rule, space: spaces.first?.name, moreSpaces: spaces.count > 1),
                selected: rule == draft.rule, target: self, action: #selector(rulePressed(_:)), slack: true)
            row.radio.tag = index
            if rule == draft.rule, rule.namesSpace {
                row.accessory.addArrangedSubview(spaceAllowList(spaces))
            }
            return row
        }
        let label = FormKit.label(FormsCopy.visibility, font: FormKit.fieldLabelFont, ink: .bodyText)
        let list = FormChoiceList(question: FormsCopy.visibility, rows: choices, spacing: Self.ruleGap)
        return AppKitChoiceRows.joinRuleGroup(question: label, list: list, gap: Self.questionGap)
    }

    /// Selected spaces and the action that opens the shared native menu.
    private func spaceAllowList(_ spaces: [ScopeSpace]) -> NSView {
        let add = FormButton(symbol: SymbolUse(.plus, RecipientTokenView.glyphSize, .medium), label: FormsCopy.addAllowedSpace)
        add.target = self
        add.action = #selector(addSpacePressed(_:))
        add.isEnabled = spaces.count < context.joinedSpaces.count
        let chips = spaces.map(spaceChip)
        let list = AppKitChoiceRows.joinRuleAccessories(chips: chips, add: add)
        if !missingAllowedSpace {
            return list
        }
        return AppKitChoiceRows.joinRuleProblem(controls: list, notice: FormWeatherLine(RoomCopy.problem(.allowedSpaceMissing)))
    }

    /// The picture, name and existing remove control for one selected space.
    private func spaceChip(_ space: ScopeSpace) -> NSView {
        let side = PeopleTokenLayout.height
        let avatar = AvatarView(side: side, surface: .card)
        avatar.show(.roomMonogram(roomID: space.id.rawValue, name: space.name), photo: space.photo, from: spacePhotos)
        avatar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            avatar.widthAnchor.constraint(equalToConstant: side),
            avatar.heightAnchor.constraint(equalToConstant: side),
        ])
        let chip = RecipientTokenView(
            title: space.name, spokenName: space.name, help: space.name, font: FormKit.inputFont, ink: FabricColor.color(.bodyText),
            leading: avatar, flushLeading: true, removeImage: FabricSymbol.image(SymbolUse(.xmark, RecipientTokenView.glyphSize, .medium)),
            removeLabel: FormsCopy.removeAllowedSpace(space.name), maximumTitleWidth: AppKitChoiceRows.spaceNameMaximum
        ) { (FabricColor.color(.mentionOtherFill), nil) }
        chip.setAccessibilityRole(.group)
        chip.onRemove = { [weak self] in
            guard let self else { return }
            let ids = Self.allowedSpaces(in: draft, context: context).map(\.id)
            changeAllowedSpaces(to: ids.filter { $0 != space.id })
        }
        return chip
    }

    /// Opens a menu of the joined spaces that can still be added.
    @objc private func addSpacePressed(_ sender: NSButton) {
        let selected = Set(Self.allowedSpaces(in: draft, context: context).map(\.id))
        let available = context.joinedSpaces.filter { !selected.contains($0.id) }
        let menu = NSMenu()
        for space in available {
            let title = context.spaceTitle(space.id)
            let item = NSMenuItem(title: title, action: #selector(addSpaceChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = space.id.rawValue
            menu.addItem(item)
        }
        showSpaceMenu(menu, sender)
    }

    /// Adds a space from the menu by its ID, even when multiple joined spaces share a name.
    @objc private func addSpaceChosen(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let id = try? RoomId(raw) else { return }
        let spaces = Self.allowedSpaces(in: draft, context: context).map(\.id)
        guard !spaces.contains(id), context.joinedSpaces.contains(where: { $0.id == id }) else { return }
        changeAllowedSpaces(to: spaces + [id])
    }

    /// Places the new allow list into the draft and clears the inline refusal.
    private func changeAllowedSpaces(to spaces: [RoomId]) {
        draft.allowedSpaceIDs = spaces
        missingAllowedSpace = false
        forgetRefusal()
        showStep(2)
    }

    /// Anyone's address ([C69]'s field): "Address" over a 36 pt field holding the local part, filled from the name until
    /// the person types one, the full address under it, and in its place what Next found wrong.
    private func addressField() -> NSView {
        let box = FormTextBox(dialogText: draft.address, placeholder: FormsCopy.addressFieldPlaceholder)
        box.onChange = { [weak self] text in self?.addressChanged(text) }
        box.onReturn = { [weak self] in self?.next() }
        addressBox = box
        let line = FormKit.label(addressHelp, font: FormKit.helpFont, ink: .metaText, lines: 2)
        addressLine = line
        return Self.dialogField(FormsCopy.addressLabel, box, help: line)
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
        let previous = draft.address
        draft.typedAddress = text
        addressProblem = nil
        addressLine?.stringValue = addressHelp
        if previous != draft.address { forgetRefusal() }
    }

    /// A new address, name or rule makes what the last Create was refused for stale: the form goes back to editing
    /// without it, so step 3 never shows a refusal of an address it no longer sends.
    private func forgetRefusal() {
        if case .editing(let problems, let failure) = model.state, !problems.isEmpty || failure != nil {
            model.reset()
        }
    }

    private var hasAddressRefusal: Bool {
        guard draft.rule == .public, case .editing(_, let failure?) = model.state else { return false }
        return Self.refusesAddress(failure)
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
        let addressRefused = hasAddressRefusal
        let create = FormKit.dialogButton(
            addressRefused ? FormsCopy.changeAddress : (state == .timedOut ? FormsCopy.creatingLabel : FormsCopy.create), style: .green)
        create.refusesFirstClick = true
        create.target = self
        create.action = #selector(createPressedButton)
        create.keyEquivalent = "\r"
        create.isEnabled = !creationLocked && (addressRefused || !draft.people.contains(where: \.isUnknown))
        if state == .creating {
            AppKitFormLayout.installPendingIndicator(SlackSpinnerView(side: FormFeedbackStyle.progressSide), in: create, label: FormsCopy.creatingLabel)
        }
        let notice = notice(for: state)
        let waiting = state == .timedOut
        var body: [NSView] = waiting ? [notice, field].compactMap { $0 } : [field]
        if !creationLocked, !context.isSpace, draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let fallback = RoomListText.unjoinedName(nil, address: draft.rule == .public ? draft.address : nil)
            let name = FormTextBox(dialogText: "", placeholder: fallback)
            name.showRemaining(of: Self.nameLimit)
            name.onReturn = { [weak self] in
                guard let self else { return }
                hostWindow?.makeFirstResponder(picker?.field.input)
            }
            nameBox = name
            body.insert(Self.dialogField(FormsCopy.nameLabel, name), at: 0)
        }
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
        let problem = picker.invalidRecipient(draft.people).map { FormKit.label($0, font: FormKit.helpFont, ink: .inputError, lines: 0) }
        return [box, problem, picker.panel].compactMap { $0 }
    }

    /// A step in Slack's modal, as tall as its content; step 3 keeps a fixed height for the picker's suggestions.
    private func stepSheet(
        body: [NSView], spacing: CGFloat = 16, step: Int, buttons: [FormButton], subtitle: NSView? = nil, notice: NSView? = nil
    ) -> FormSheetView {
        let fits = step < 3
        let viewport = AppKitFormViewport(spacing: spacing, sizing: fits ? .fitParent : .fillSheet, contents: .fields)
        viewport.show(body, parentHeight: AppKitFormViewport.defaultParentHeight)
        let sheet = FormSheetView(
            width: SheetShellSize.standard.width, title: sheetTitle, subtitle: subtitle, body: [viewport, FormKit.gap(Self.bodyTail)], spacing: 0,
            step: FormsCopy.step(step, of: stepCount), buttons: buttons, notice: notice, titleGap: Self.bodyOffset,
            height: fits ? nil : AppKitFormViewport.steppedSheetHeight, modal: true
        )
        fittedBody = fits ? viewport : nil
        return sheet
    }

    /// Whether a person chip offers Co-creator: rooms only, on a version with additional creators (3.17.2).
    private var offersCoCreators: Bool {
        !context.isSpace && model.offer.coCreators == .offered
    }

    /// The chips changed: the draft follows them, and step 3 is drawn again when the co-creator line comes or goes.
    private func peopleChanged(_ tokens: [PersonToken]) {
        guard !creationLocked else { return }
        let lineShown = draft.people.contains(where: \.isCoCreator)
        let previousProblem = picker?.invalidRecipient(draft.people)
        draft.people = tokens
        if stepShown == 3, lineShown != tokens.contains(where: \.isCoCreator) || previousProblem != picker?.invalidRecipient(tokens) {
            showStep(3)
        }
    }

    /// The audience shown on the last step also accompanies the provisional
    /// room heading, until the synced join rule is available.
    private var audience: String {
        let spaces = Self.allowedSpaces(in: draft, context: context)
        let allowed = spaces.isEmpty ? nil : spaces.map { context.spaceTitle($0.id) }.formatted(.list(type: .or))
        return FormsCopy.joinRuleLabel(draft.rule, space: allowed)
    }

    /// The glyph of the chosen rule and the name, under the title from step 2 on; nil while the name is empty.
    private func subtitle() -> NSView? {
        guard !draft.name.isEmpty else {
            return nil
        }
        let glyph = NSImageView(image: (draft.rule == .public ? IconOutline.inlineHash : .inlineLock).image(side: Self.subtitleGlyphSide))
        glyph.hideFromVoiceOver()
        glyph.contentTintColor = FabricColor.color(.nameText)
        glyph.imageScaling = .scaleNone
        glyph.translatesAutoresizingMaskIntoConstraints = false
        glyph.setContentHuggingPriority(.required, for: .horizontal)
        let title = stepShown == 3 ? "\(draft.name) · \(audience)" : draft.name
        return FormKit.row([glyph, FormKit.label(title, font: FormKit.metaFont, ink: .nameText)], spacing: 2)
    }

    /// The weather line for a refusal or a timeout, nil otherwise. An address the server refused (taken or not valid) or
    /// the model found wrong offers Change Address, which returns to the address field, since sending it again would be
    /// refused again; any other refusal is said alone, Create being the way to try again.
    private func notice(for state: CreateRoomState) -> NSView? {
        switch state {
        case .editing(let problems, let failure):
            if let failure {
                if Self.refusesAddress(failure) {
                    let address = FormsCopy.fullAddress(draft.address, server: context.server)
                    return FormWeatherLine(address + " " + RoomAdminCopy.failure(failure))
                }
                // An account limit is said with the server's name, and Learn More opens its page when the server gave an
                // http(s) one (DESIGN 3.21.3, C-303).
                if let limit = RoomAdminCopy.accountLimit(failure, server: context.server) {
                    limitPage = RoomAdminCopy.limitPage(failure)
                    guard limitPage != nil else {
                        return FormWeatherLine(limit)
                    }
                    return FormWeatherLine(limit, buttonTitle: FormsCopy.learnMore, target: self, action: #selector(learnMorePressed))
                }
                // Create, under the line, is the one way to send it again: no second, smaller Try Again (V1N-13).
                return FormWeatherLine(RoomAdminCopy.failure(failure))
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
        if let nameBox, draft.name != nameBox.text {
            forgetRefusal()
            draft.name = nameBox.text
        }
        if let topicBox { draft.topic = topicBox.text }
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
        if stepShown == 2, draft.rule.namesSpace, Self.allowedSpaces(in: draft, context: context).isEmpty {
            missingAllowedSpace = true
            showStep(2)
            return
        }
        if stepShown == 2,
            let problem = CreateRoomModel.addressProblem(draft.rule == .public ? draft.address : "", visibility: visibility(of: draft.rule), server: context.server)
        {
            addressProblem = problem
            showStep(2)
            return
        }
        showStep(min(stepShown + 1, stepCount))
    }

    private func visibility(of rule: FormJoinRule) -> RoomVisibility {
        rule == .public ? .publicRoom : .privateRoom
    }

    /// Change Address was pressed: step 2 with the address field focused.
    @objc private func changeAddressPressed() {
        showStep(2)
    }

    /// Learn More was pressed: the account limit's page in the default browser.
    @objc private func learnMorePressed() {
        limitPage.map(openPage)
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
        missingAllowedSpace = false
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
        if hasAddressRefusal {
            changeAddressPressed()
            return
        }
        if stepShown == 3 {
            picker?.commitTyped()
        }
        guard !draft.people.contains(where: \.isUnknown) else { return }
        keepFields()
        model.create(Self.fields(of: draft, context: context), audience: draft.rule.namesSpace || draft.rule.asks ? audience : nil)
        if model.state == .creating, stepShown == 3 {
            drawn = model.state
            showStep(3)
        }
    }

    /// The model's fields for `draft` opened in `context`: Anyone makes a public room under the draft's address (the one
    /// typed, else the name's letters and digits joined by hyphens). Space rules use the chosen allow list, and
    /// the space switch places the room in the scope where the account may add rooms. A grey chip's text goes
    /// with the invitees, one entry between commas, so the model names it as not a Matrix ID instead of the person being
    /// dropped.
    package static func fields(of draft: NewRoomDraft, context: NewRoomContext) -> CreateRoomFields {
        let visibility: RoomVisibility = draft.rule == .public ? .publicRoom : .privateRoom
        let joining: CreationJoining =
            switch draft.rule {
            case .restricted, .knockRestricted:
                .spaceMembers(allowedSpaces(in: draft, context: context).map(\.id), mayRequest: draft.rule.asks)
            case .knock:
                .requests
            case .invite, .public:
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
