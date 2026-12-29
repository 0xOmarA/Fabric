package import AppKit
internal import FabricComponents

/// One of the main window's questions or messages (the app role's `SheetPrompts`) drawn as Slack draws its own confirm
/// dialogs, never the
/// system's alert (DESIGN.md 3.30.1; `states/046`, `states/049`, `states/051`, `states/055`, `states/058`, `states/059`):
/// Slack's dialog anatomy (`FormSheetView`'s `dialog`), 480 pt wide on `cardBackground`, the question in 22 pt Lato
/// Black `bodyText` with Slack's close ×, the detail in 15 pt `bodyText`, then the question's own control (Slack's checkbox with its line in 13 pt
/// `metaText`, New Message's 45.5 pt field, Forward…'s conversation menu), and the footer's buttons trailing: Cancel
/// outlined, then the confirming button filled, Slack's green, or its red for a question that destroys something. The
/// filled button's white title is 15 pt Semibold, as Slack's reads lighter than its Bold "Cancel". A message has one
/// green OK and no close × (`states/058`); Escape closes it as OK does.
///
/// Return presses the selected safe default. A destructive action requires an explicit press. Escape, the close ×
/// and Cancel cancel. `onEnd` receives `.alertFirstButtonReturn` to confirm or `.cancel` to dismiss.
///
/// ```swift
/// let sheet = PromptSheet(question: PromptQuestion(title: "Leave this room?", detail: "", confirm: "Leave", cancel: "Cancel"))
/// sheet.onEnd = { response in holder.endSheet(sheet.window, returnCode: response) }
/// ```
package final class PromptSheet: FormSheetController {
    package static let width: CGFloat = 480

    /// The footer's buttons, in their displayed order.
    package private(set) var buttons: [FormButton] = []
    /// The confirming button: the question's, OK for a message.
    package private(set) var confirmButton: FormButton?
    /// Cancel, for a question.
    package private(set) var cancelButton: FormButton?
    /// The detail under the question, when it has one.
    package private(set) var detailLabel: NSTextField?
    private weak var detailViewport: AppKitFormViewport?
    /// The question's checkbox, when it asks with one.
    package private(set) var checkbox: QuitCheckbox?
    /// The line under the checkbox.
    package private(set) var checkboxLine: NSTextField?
    /// New Message's field.
    package private(set) var field: FormTextBox?
    /// The line under the field, when the question has one (Remove's and Ban's "The reason is not encrypted.").
    package private(set) var fieldLine: NSTextField?
    /// A control beside a single-value field, such as a stepper.
    private var fieldAccessory: NSView?
    /// The question's own control under its detail (Jump to Date…'s calendar).
    package private(set) var control: NSView?
    /// The labelled fields of a question that asks for several values (Add Link's Text and Link), top to bottom.
    package private(set) var fields: [FormTextBox] = []
    /// The line under the fields that says why the values can't be used, hidden until it has something to say.
    package private(set) var errorLabel: NSTextField?
    /// Ends the sheet with a response; the asker sets it before the sheet begins.
    package var onEnd: @MainActor (NSApplication.ModalResponse) -> Void = { _ in }
    /// Decides whether the confirming button may end the sheet; New Message's checks the typed Matrix ID and shows the
    /// sentence that asks again when it is not one.
    package var confirms: @MainActor (PromptSheet) -> Bool = { _ in true }

    /// The rule for a single-value prompt, if it has input to validate before closing.
    private let inputRule: (@MainActor (String) -> String?)?

    /// What the sheet asks.
    private let kind: PromptSheetKind
    /// A wider measure for the shared choice sheet where it starts the Permissions form.
    private var contentWidth: CGFloat?

    /// The first keyboard stop in a form that supplies its own field.
    private weak var controlFocus: NSView?

    /// The sheet's window: what the window's sheets begin, and what renders draw.
    package private(set) lazy var window: SheetWindow = makeWindow()

    /// A sheet asking `question`, with `option`'s checkbox when given.
    package init(question: PromptQuestion, option: PromptOption? = nil) {
        kind = .question(question, option)
        inputRule = nil
        super.init()
        onCancel = { [weak self] in self?.onEnd(.cancel) }
    }

    /// A sheet asking `question` with `control` under its detail (New Message's field, Forward…'s menu).
    package init(question: PromptQuestion, field: FormTextBox, accessory: NSView? = nil, validation: (@MainActor (String) -> String?)? = nil) {
        kind = .field(question)
        inputRule = validation
        super.init()
        self.field = field
        fieldAccessory = accessory
        onCancel = { [weak self] in self?.onEnd(.cancel) }
    }

    /// A sheet `width` wide (the prompts' own without one) asking `question` with `fields` under its detail, each under
    /// its label, the first that `focused` names taking the focus (Add Link: Text, then Link).
    package init(question: PromptQuestion, fields: [(label: String, box: FormTextBox)], focused: Int = 0, width: CGFloat? = nil, other: String? = nil) {
        kind = .fields(question, labels: fields.map(\.label), focused: focused, other: other)
        inputRule = nil
        super.init()
        self.fields = fields.map(\.box)
        contentWidth = width
        onCancel = { [weak self] in self?.onEnd(.cancel) }
    }

    /// A sheet asking `question` with `control` under its detail (Jump to Date…'s calendar).
    package init(question: PromptQuestion, control: NSView, width: CGFloat? = nil, focus: NSView? = nil) {
        kind = .control(question)
        inputRule = nil
        super.init()
        self.control = control
        controlFocus = focus
        contentWidth = width
        onCancel = { [weak self] in self?.onEnd(.cancel) }
    }

    /// A sheet telling `message`, with one OK.
    package init(message: String, ok: String) {
        kind = .message(message, ok)
        inputRule = nil
        super.init()
        onCancel = { [weak self] in self?.onEnd(.alertFirstButtonReturn) }
    }

    /// Slack's one-button alert with a title, its sentence under it and OK, the default; `other`, when given, is an
    /// outlined button before OK that ends the sheet with `.alertSecondButtonReturn`. Escape answers OK.
    package init(alert title: String, detail: String, ok: String, other: String?) {
        kind = .alert(title, detail, ok, other)
        inputRule = nil
        super.init()
        onCancel = { [weak self] in self?.onEnd(.alertFirstButtonReturn) }
    }

    /// Gives the visible answer buttons their configurable commands while this sheet owns the keyboard.
    package func registerAnswerShortcuts(cancel: ShortcutCommand, confirm: ShortcutCommand) {
        window.shortcuts.register(
            cancel, isEnabled: { [weak self] in self?.cancelButton?.isEnabled == true },
            repetition: .singlePress, perform: { [weak self] in self?.cancelPressed() })
        window.shortcuts.register(
            confirm, isEnabled: { [weak self] in self?.confirmButton?.isEnabled == true },
            repetition: .singlePress, perform: { [weak self] in self?.confirmPressed() })
    }

    override package func viewDidLoad() {
        super.viewDidLoad()
        var body: [NSView] = []
        let title: String
        let closeLabel: String
        switch kind {
        case .question(let question, let option):
            title = question.title
            closeLabel = FormsCopy.close
            body = detail(question.detail)
            if !question.recipients.isEmpty {
                let viewport = AppKitFormViewport(spacing: 8)
                viewport.scrollerStyle = .legacy
                let rows = question.recipients.map { FormKit.label($0, font: FormKit.bodyFont, ink: .bodyText, lines: 0) }
                viewport.show(rows, parentHeight: AppKitFormViewport.defaultParentHeight)
                detailViewport = viewport
                body.append(viewport)
            }
            if let option {
                let box = QuitCheckbox(title: option.title)
                box.isOn = option.isOn
                checkbox = box
                let line = FormKit.label(option.line, font: FormKit.helpFont, ink: .metaText, lines: 0)
                checkboxLine = line
                // The line hangs under the checkbox's words, past the square and its 8 pt gap.
                let indented = NSView()
                indented.translatesAutoresizingMaskIntoConstraints = false
                indented.addSubview(line)
                NSLayoutConstraint.activate([
                    line.leadingAnchor.constraint(equalTo: indented.leadingAnchor, constant: DetailsCheckbox.side + 8),
                    line.trailingAnchor.constraint(equalTo: indented.trailingAnchor),
                    line.topAnchor.constraint(equalTo: indented.topAnchor),
                    line.bottomAnchor.constraint(equalTo: indented.bottomAnchor),
                ])
                let column = FormKit.column([box, indented], spacing: 4)
                FormKit.fillWidth(column)
                body.append(column)
            }
            footer(question)
        case .field(let question):
            title = question.title
            closeLabel = FormsCopy.close
            body = detail(question.detail)
            if let field {
                let input = fieldAccessory.map { accessory -> NSView in
                    AppKitFormLayout.inputRow(field: field, accessory: accessory)
                } ?? field
                body.append(input)
            }
            if !question.fieldLine.isEmpty {
                let line = FormKit.label(question.fieldLine, font: FormKit.helpFont, ink: .metaText, lines: 0)
                fieldLine = line
                body.append(line)
            }
            if inputRule != nil {
                body.append(makeErrorLine())
            }
            footer(question)
        case .fields(let question, let labels, _, let other):
            title = question.title
            closeLabel = FormsCopy.close
            body = detail(question.detail) + [fieldColumn(labels)]
            footer(question)
            if let other {
                let button = FormKit.dialogButton(other, style: .outlined)
                button.target = self
                button.action = #selector(otherPressed)
                buttons.insert(button, at: 0)
            }
        case .alert(let alertTitle, let text, let ok, let other):
            title = alertTitle
            closeLabel = ok
            body = detail(text)
            let button = FormKit.dialogFilledButton(ok, style: .green)
            button.target = self
            button.action = #selector(confirmPressed)
            button.keyEquivalent = "\r"
            confirmButton = button
            if let other {
                let second = FormKit.dialogButton(other, style: .outlined)
                second.target = self
                second.action = #selector(otherPressed)
                cancelButton = second
                buttons = [second, button]
            } else {
                buttons = [button]
            }
        case .control(let question):
            title = question.title
            closeLabel = FormsCopy.close
            body = detail(question.detail) + [control].compactMap { $0 }
            footer(question)
        case .message(let message, let ok):
            title = message
            closeLabel = ok
            let button = FormKit.dialogFilledButton(ok, style: .green)
            button.target = self
            button.action = #selector(confirmPressed)
            button.keyEquivalent = "\r"
            confirmButton = button
            buttons = [button]
        }
        // Slack's dialog opens with its green primary button focused, drawn with Slack's focus ring (`states/048`,
        // `states/051`); a field takes the keyboard instead where the sheet has one, and a red action never opens focused,
        // as Return never presses it. Slack's one-button alert opens with its OK unringed (`states/058`, C-425): Return
        // still answers it, and Tab gives it the keyboard.
        if !opensUnringed, let primary = buttons.first(where: { $0.keyEquivalent == "\r" }) {
            primary.ringFollowsFocus = true
        }
        let form = FormSheetView(width: contentWidth ?? Self.width, title: title, body: body, buttons: buttons, closeLabel: closeLabel, dialog: true)
        detailViewport?.fit(in: form, parentHeight: AppKitFormViewport.defaultParentHeight)
        show(form, firstResponder: openingResponder)
        // The sheet's window takes this title, which names it for VoiceOver (`SheetWindow`).
        self.title = title
        if let field, inputRule != nil {
            refreshInput(field.text, edited: false)
            field.onChange = { [weak self] in self?.refreshInput($0, edited: true) }
        }
        if case .message = kind {
            sheet?.close.isHidden = true
        }
        if case .alert = kind {
            // Slack's one-button alert has no close × (`states/058`); Escape still closes it as OK does.
            sheet?.close.isHidden = true
        }
    }

    /// What takes the keyboard when the sheet shows: the field asked for, else the green primary button, except a
    /// one-button alert's OK.
    private var openingResponder: NSView? {
        firstField ?? controlFocus ?? (opensUnringed ? nil : buttons.first { $0.keyEquivalent == "\r" })
    }

    /// Whether the sheet tells something with OK alone, which Slack opens with no button focused (`states/058`).
    private var opensUnringed: Bool {
        switch kind {
        case .message: true
        case .alert(_, _, _, let other): other == nil
        default: false
        }
    }

    /// The field that takes the focus when the sheet shows.
    private var firstField: NSTextField? {
        if case .fields(_, _, let focused, _) = kind, fields.indices.contains(focused) {
            return fields[focused].field
        }
        return field?.field
    }

    /// The sentence after the field or fields, initially hidden, in a place one line tall that the sheet keeps while it
    /// is hidden: a one-line error then shows without the sheet growing, its fields and caret moving up and its buttons
    /// down (B-82); a longer error still takes the lines it needs.
    private func makeErrorLine() -> NSView {
        let line = FormKit.label("", font: FormKit.helpFont, ink: .inputError, lines: 0)
        errorLabel = line
        line.isHidden = true
        let place = NSView()
        place.translatesAutoresizingMaskIntoConstraints = false
        place.addSubview(line)
        NSLayoutConstraint.activate([
            line.topAnchor.constraint(equalTo: place.topAnchor),
            line.leadingAnchor.constraint(equalTo: place.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: place.trailingAnchor),
            place.heightAnchor.constraint(greaterThanOrEqualToConstant: NSLayoutManager().defaultLineHeight(for: FormKit.helpFont).rounded(.up)),
            place.bottomAnchor.constraint(greaterThanOrEqualTo: line.bottomAnchor),
        ])
        let hug = place.heightAnchor.constraint(equalToConstant: 0)
        hug.priority = .defaultLow
        hug.isActive = true
        return place
    }

    /// Reflects an edit's validity in the original prompt. An untouched empty field does not start with an error.
    private func refreshInput(_ raw: String, edited: Bool) {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let refusal = inputRule?(value)
        confirmButton?.isEnabled = refusal == nil
        updateFieldError(edited || !value.isEmpty ? refusal : nil)
    }

    /// Updates an existing field's validation without replacing the field or its active editor.
    package func updateFieldError(_ message: String?) {
        guard let errorLabel else { return }
        if let message {
            if errorLabel.isHidden || errorLabel.stringValue != message {
                showError(message)
            }
        } else if !errorLabel.isHidden {
            errorLabel.isHidden = true
            view.layoutSubtreeIfNeeded()
        }
    }

    /// Shows `text` under the fields of a question, where the user looks for why the
    /// values can't be used; VoiceOver announces it.
    package func showError(_ text: String) {
        guard let errorLabel else {
            return
        }
        errorLabel.stringValue = text
        errorLabel.isHidden = false
        SystemAccessibilityPoster().announce(text, priority: .medium, from: errorLabel)
        view.layoutSubtreeIfNeeded()
    }


    /// The detail in 15 pt `bodyText`, or nothing for an empty one.
    /// Each field under its label, spaced as Slack's dialog spaces them, with the error line under the last.
    private func fieldColumn(_ labels: [String]) -> NSView {
        let groups: [NSView] = zip(labels, fields).map { label, box in
            let group = FormKit.labelled(label, box)
            group.setCustomSpacing(Self.fieldLabelGap, after: group.arrangedSubviews[0])
            return group
        }
        let column = FormKit.column(groups + [makeErrorLine()], spacing: Self.fieldGap)
        if let last = groups.last {
            column.setCustomSpacing(Self.errorGap, after: last)
        }
        FormKit.fillWidth(column)
        return column
    }

    /// The space from a field's label to its box in Slack's dialog.
    private static let fieldLabelGap: CGFloat = 10
    /// The space from one field's box to the next field's label in Slack's dialog.
    private static let fieldGap: CGFloat = 22
    /// The space from the last field to the error line, which with it fills Slack's gap above the actions.
    private static let errorGap: CGFloat = 4

    override package func viewDidLayout() {
        detailViewport?.fitLaidOut(inParent: hostWindow?.sheetParent?.frame.height ?? AppKitFormViewport.defaultParentHeight, wholeRows: true)
        super.viewDidLayout()
    }

    /// Review all the addresses without moving focus away from the safe default.
    override package func keyDown(with event: NSEvent) {
        guard let scroll = detailViewport, let document = scroll.documentView,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty else {
            super.keyDown(with: event)
            return
        }
        let visible = scroll.documentVisibleRect
        let frames = scroll.rows.map { $0.convert($0.bounds, to: document) }
        let previous = frames.last { $0.minY < visible.minY }
        let next = frames.first { $0.maxY > visible.maxY }
        let top: CGFloat
        switch event.specialKey {
        case .home?: top = 0
        case .end?: top = document.bounds.height
        case .upArrow?: top = previous?.minY ?? 0
        case .downArrow?: top = next == frames.last ? document.bounds.height : (next?.maxY ?? visible.maxY) - visible.height
        // Start with the first unseen address. A fixed distance can skip
        // part of an address when only some entries occupy two lines.
        case .pageUp?: top = (previous?.maxY ?? 0) - visible.height
        case .pageDown?: top = next?.minY ?? document.bounds.height
        default:
            super.keyDown(with: event)
            return
        }
        let clip = scroll.contentView
        let requested = clip.bounds.offsetBy(dx: 0, dy: top - clip.bounds.minY)
        clip.scroll(to: clip.constrainBoundsRect(requested).origin)
        scroll.reflectScrolledClipView(clip)
    }

    private func detail(_ text: String) -> [NSView] {
        guard !text.isEmpty else {
            return []
        }
        let label = FormKit.label(text, font: FormKit.bodyFont, ink: .bodyText, lines: 0)
        detailLabel = label
        return [label]
    }

    /// Places Cancel first and the action last, keeps destructive confirmations red, and makes Cancel the Return key's
    /// default where the question asks for a safe default.
    private func footer(_ question: PromptQuestion) {
        let title = question.confirm
        let destructive = question.destructive
        // The action keeps its meaning and colour even when Return is deliberately bound to Cancel.
        let cancelOnReturn = question.defaultButton == .cancel
        let cancel = FormKit.dialogButton(question.cancel, style: .outlined)
        cancel.target = self
        cancel.action = #selector(cancelPressed)
        cancel.keyEquivalent = cancelOnReturn ? "\r" : "\u{1b}"
        let confirm = FormKit.dialogFilledButton(title, style: destructive ? .destructive : .green, minimumWidth: question.confirmSpan.minimumWidth)
        confirm.target = self
        confirm.action = #selector(confirmPressed)
        confirm.keyEquivalent = destructive || cancelOnReturn ? "" : "\r"
        confirm.refusesFirstClick = question.reach == .others
        cancelButton = cancel
        confirmButton = confirm
        buttons = [cancel, confirm]
    }

    /// Shows `text` as the detail, in place of the one shown (New Message's sentence that asks again).
    package func showDetail(_ text: String) {
        detailLabel?.stringValue = text
        view.layoutSubtreeIfNeeded()
    }

    /// The confirming button: ends the sheet confirmed, where `confirms` lets it.
    @objc private func confirmPressed() {
        if let field, inputRule != nil {
            refreshInput(field.text, edited: true)
        }
        guard confirmButton?.isEnabled == true, confirms(self) else {
            return
        }
        onEnd(.alertFirstButtonReturn)
    }

    @objc private func cancelPressed() {
        onEnd(.cancel)
    }

    /// An alert's button before OK.
    @objc private func otherPressed() {
        onEnd(.alertSecondButtonReturn)
    }

    /// The sheet's window: titled only so it can be a sheet, its title bar transparent and its buttons removed, sized to
    /// the sheet.
    private func makeWindow() -> SheetWindow {
        let window = SheetWindow(contentViewController: self)
        window.styleMask = [.titled, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        window.isReleasedWhenClosed = false
        // The view loads before this window exists, so the field asked for focus, or the green primary button, takes it
        // when the sheet begins.
        window.initialFirstResponder = openingResponder
        return window
    }
}

/// The words of a question a `PromptSheet` asks.
nonisolated package struct PromptQuestion: Sendable, Equatable {
    /// The question, the sheet's title.
    package let title: String
    /// What confirming does, under the title; empty for none.
    package let detail: String
    /// One complete address per row in an invitation review.
    package let recipients: [String]
    /// The confirming button's title.
    package let confirm: String
    package let cancel: String
    /// Whether confirming destroys something: the button is Slack's red and gives up Return.
    package let destructive: Bool
    /// Which button Return presses.
    package let defaultButton: PromptDefaultButton
    /// Whom confirming reaches: a question whose confirm others see (Leave, Remove, Save Changes, Forward, Send Location,
    /// the default) has a confirming button that refuses the first click from another app (`FirstClick.swift`); one that
    /// only acts on this Mac (Jump to Date's Go, a link's Apply) takes it.
    package let reach: FirstClickReach
    /// The line under a question's field, in `metaText`; empty for none.
    package let fieldLine: String
    /// How wide the confirming button is: its own title's, or the account departures' shared width.
    package let confirmSpan: PromptConfirmSpan

    /// A question from its words.
    package init(
        title: String, detail: String, confirm: String, cancel: String, destructive: Bool = false, defaultButton: PromptDefaultButton = .confirm,
        reach: FirstClickReach = .others, fieldLine: String = "", confirmSpan: PromptConfirmSpan = .ownTitle, recipients: [String] = []
    ) {
        self.confirmSpan = confirmSpan
        self.title = title
        self.detail = detail
        self.recipients = recipients
        self.confirm = confirm
        self.cancel = cancel
        self.destructive = destructive
        self.defaultButton = defaultButton
        self.reach = reach
        self.fieldLine = fieldLine
    }
}

/// Presents a Settings question on that pane's window and reports the answer to its model.
package typealias PresentSettingsConfirmation = @MainActor (PromptQuestion, @escaping @MainActor (Bool) -> Void) -> Void

/// How wide a question's confirming button is.
nonisolated package enum PromptConfirmSpan: Sendable, Equatable {
    /// As its own title needs.
    case ownTitle
    /// As wide as the widest account departure's destructive button (`DepartureAnswerRow`), so Sign Out's question and
    /// the departure consents beside it put Cancel at one place (B-78).
    case accountDeparture

    /// The least width this span gives, on the main actor where buttons are measured.
    @MainActor var minimumWidth: CGFloat {
        switch self {
        case .ownTitle: 0
        case .accountDeparture: DepartureAnswerRow.destructiveWidth
        }
    }
}

/// Which button of a question Return presses.
nonisolated package enum PromptDefaultButton: Sendable, Equatable {
    /// The confirming button (unless it destroys something): Cancel outlined, then the confirming button filled.
    case confirm
    /// Cancel, for a question whose safe answer is no (a link whose text shows another address): the confirming button
    /// before Cancel. A destructive action stays red and its Cancel is outlined.
    case cancel
}

/// The checkbox a `PromptSheet` asks with: its words, the line under it, and whether it starts ticked.
nonisolated package struct PromptOption: Sendable, Equatable {
    /// The checkbox's words.
    package let title: String
    /// The line under it.
    package let line: String
    /// Whether it starts ticked.
    package let isOn: Bool

    package init(title: String, line: String, isOn: Bool) {
        self.title = title
        self.line = line
        self.isOn = isOn
    }
}

/// What a `PromptSheet` asks.
private enum PromptSheetKind {
    /// A yes-or-no question, with an optional checkbox.
    case question(PromptQuestion, PromptOption?)
    /// A question with a text field under it.
    case field(PromptQuestion)
    /// A question with labelled text fields under it, the focused one first to take the focus.
    case fields(PromptQuestion, labels: [String], focused: Int, other: String?)
    /// A question with its own control under it.
    case control(PromptQuestion)
    /// A message with one OK.
    case message(String, String)
    /// An alert: its title, its sentence, OK and the optional button before it.
    case alert(String, String, String, String?)
}
