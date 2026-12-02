package import AppKit
internal import FabricComponents
internal import FabricPresentation
package import FabricRuntime

/// The quit dialog (DESIGN.md 3.30.4; PN's `QuitSheetModel`, ES 1.8.11), drawn as Slack draws its own confirm dialogs
/// (`states/046`, [S30]) rather than as the system's alert: Slack's modal anatomy (`FormSheetView`), titled "Fabric
/// can't notify you while it's closed" in 22 pt Bold with the close ×, no app icon. One reason: its sentence in 15 pt,
/// Slack's checkbox "Don't ask again" under it, and the footer's fix outlined, Cancel outlined and Quit Anyway, the
/// default, in Slack's red with Slack's focus ring and its white title in 15 pt Semibold, as Slack's "Delete" reads
/// lighter than its Bold "Cancel" (quitting is what loses the notifications). Several reasons: one row per reason (its warning
/// glyph, its sentence, its fix as a small outlined button trailing and its own "Don't ask again" under the sentence),
/// and the footer's Cancel and Quit Anyway. The close ×, Escape and Cancel cancel.
///
/// ```swift
/// let quit = QuitAlert(model: sheet)
/// window.beginSheet(quit.window)
/// ```
package final class QuitAlert: FormSheetController {
    /// The model the dialog asks for.
    package let model: QuitSheetModel
    /// The reason rows of the several-reasons form.
    package private(set) var rows: [QuitReasonRow] = []
    /// The footer's buttons, leading to trailing: the one reason's fix, Cancel, Quit Anyway.
    package private(set) var buttons: [FormButton] = []
    /// The one reason's "Don't ask again", nil with several reasons.
    package private(set) var suppression: QuitCheckbox?
    /// The one reason's sentence, nil with several reasons.
    package private(set) var sentence: NSTextField?
    /// The note that the reasons are those of the accounts read last, shown only while the list of accounts cannot be
    /// read.
    package private(set) var accountsNote: NSTextField?
    /// The one reason's code, when there is one reason.
    private let single: String?
    /// Whether the list of accounts could not be read, so the reasons are those of the accounts read last.
    private let unreadable: Bool
    /// The dialog's window: what a sheet or an app-modal session shows, and what renders draw.
    package private(set) lazy var window: SheetWindow = makeWindow()
    /// Whether `window` was made: a dialog laid out offscreen never is.
    package private(set) var hasWindow = false
    /// Ends the dialog once a button decided: by default it stops the app-modal session the dialog runs in when no main
    /// window shows, or ends the sheet it is on. Without it the dialog would stay open after the decision.
    package var end: @MainActor () -> Void = {}

    /// The dialog's width.
    package static let width: CGFloat = 480
    /// The width of a reason row in the several-reasons form: the dialog's width less its padding.
    package static var accessoryWidth: CGFloat {
        width - 2 * FabricMetric[.sheetPadding]
    }

    /// The dialog of `model`'s reasons.
    package init(model: QuitSheetModel) {
        self.model = model
        let reasons: [QuitReason] = if case .asking(let content) = model.state { content.reasons } else { [] }
        unreadable = if case .asking(let content) = model.state { content.accountsUnreadable } else { false }
        single = reasons.count == 1 ? reasons[0].code : nil
        super.init()
        end = { [weak self] in self?.close() }
        onCancel = { [weak self] in self?.cancelPressed() }
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Builds the dialog.
    override package func viewDidLoad() {
        super.viewDidLoad()
        let reasons: [QuitReason] = if case .asking(let content) = model.state { content.reasons } else { [] }
        var body: [NSView] = []
        var footer: [FormButton] = []
        if reasons.count == 1, let reason = reasons.first {
            let words = FormKit.label(reasonSentence(for: reason), font: FormKit.bodyFont, ink: .bodyText, lines: 0)
            sentence = words
            let box = QuitCheckbox(title: Self.suppressionTitle(for: reason.problem))
            suppression = box
            body = [words] + unreadableNote(unreadable) + [box]
            if let fix = Self.fixTitle(of: reason.problem) {
                let button = FormKit.dialogButton(fix, style: .outlined)
                button.target = self
                button.action = #selector(fixPressed)
                body.insert(button, at: 1)
            }
        } else {
            rows = reasons.map { reason in
                let fix = Self.fixTitle(of: reason.problem).map { title in
                    let target = ClosureButtonTarget { [weak self] in self?.fix(code: reason.code) }
                    targets.append(target)
                    return (title, target)
                }
                let row = QuitReasonRow(sentence: reasonSentence(for: reason), fix: fix, width: Self.accessoryWidth,
                                        suppression: Self.suppressionTitle(for: reason.problem))
                row.checkbox.onToggle = { [weak self] in self?.model.toggleDontAskAgain(code: reason.code) }
                return row
            }
            body = unreadableNote(unreadable) + rows
        }
        let cancel = FormKit.dialogButton(BannerCopy.quitCancel, style: .outlined)
        cancel.target = self
        cancel.action = #selector(cancelPressed)
        cancel.keyEquivalent = "\u{1b}"
        let quit = FormKit.dialogFilledButton(BannerCopy.quitAnyway, style: .destructive)
        quit.target = self
        quit.action = #selector(quitPressed)
        quit.keyEquivalent = "\r"
        // Slack's confirm dialog opens with its red primary button focused, drawn with Slack's focus ring (`states/046`);
        // the ring moves off it when Tab gives the keyboard to another button, so two rings never show.
        quit.ringFollowsFocus = true
        footer += [cancel, quit]
        buttons = footer
        show(FormSheetView(width: Self.width, title: BannerCopy.quitTitle, body: body, buttons: footer, closeLabel: BannerCopy.quitCancel))
    }

    /// Keeps the rows' fix targets alive.
    private var targets: [ClosureButtonTarget] = []

    /// The dialog's words before its reason rows and checkbox, as one string: the one reason's sentence, then, while
    /// the list of accounts cannot be read, the sentence that says the reasons are those of the accounts read last.
    package var informativeText: String {
        let reasons: [QuitReason] = if case .asking(let content) = model.state { content.reasons } else { [] }
        let sentences = reasons.count == 1 ? [reasonSentence(for: reasons[0])] : []
        return Self.informative(sentences, unreadable: unreadable)
    }

    /// The informative text: `sentences`, then, while the list of accounts cannot be read, the sentence that says the
    /// reasons are those of the accounts read last.
    static func informative(_ sentences: [String], unreadable: Bool) -> String {
        (sentences + (unreadable ? [BannerCopy.quitAccountsUnreadable] : [])).joined(separator: " ")
    }

    /// The note that the reasons are those of the accounts read last, while the list of accounts cannot be read; none
    /// otherwise.
    private func unreadableNote(_ unreadable: Bool) -> [NSView] {
        guard unreadable else {
            return []
        }
        let note = FormKit.label(BannerCopy.quitAccountsUnreadable, font: FormKit.bodyFont, ink: .bodyText, lines: 0)
        accountsNote = note
        return [note]
    }

    /// Each reason identifies its affected accounts when more than one account is signed in.
    private func reasonSentence(for reason: QuitReason) -> String {
        let sentence = BannerCopy.delivery(reason.problem)
        guard model.signedInAccountCount > 1 else {
            return sentence
        }
        return sentence + " This affects " + ListFormatter.localizedString(byJoining: reason.accounts.map(\.name)) + "."
    }

    /// The fix's label, as MAP §20 labels the fact's tier-2 line; nil when the reason has no fix.
    package static func fixTitle(of problem: DeliveryProblem) -> String? {
        switch BannerContent.button(for: problem) {
        case .some(.requestNotificationPermission), .some(.openNotificationPermissionSettings): "Turn On Notifications…"
        case .some(let button): BannerCopy.label(of: button)
        case .none: nil
        }
    }

    private static func suppressionTitle(for problem: DeliveryProblem) -> String {
        switch problem {
        case .notificationsNotAuthorized: "Skip warnings about notification permission"
        case .loginItemNeedsApproval: "Skip warnings about Login Items"
        case .agentNotRunning, .agentOutdated: "Skip warnings about the background process"
        default: "Skip this delivery warning"
        }
    }

    /// Quit Anyway: the one reason's "Don't ask again" tick is remembered, then the app quits.
    @objc private func quitPressed() {
        guard case .asking(let content) = model.state else {
            return
        }
        if let single, suppression?.isOn == true, content.reasons.first(where: { $0.code == single })?.dontAskAgain == false {
            model.toggleDontAskAgain(code: single)
        }
        model.quitAnyway()
        end()
    }

    /// Cancel, the close × and Escape: Fabric stays open and nothing changes.
    @objc private func cancelPressed() {
        guard case .asking = model.state else {
            return
        }
        model.cancel()
        end()
    }

    /// The one reason's fix: Fabric stays open and carries it out.
    @objc private func fixPressed() {
        guard let single else {
            return
        }
        fix(code: single)
    }

    /// The fix of the reason with `code`, then the dialog ends at once.
    private func fix(code: String) {
        guard case .asking = model.state else {
            return
        }
        model.fix(code: code)
        end()
    }

    /// The dialog's window: titled only so it can be a sheet, its title bar transparent and its buttons removed, sized to
    /// the dialog.
    private func makeWindow() -> SheetWindow {
        hasWindow = true
        let window = SheetWindow(contentViewController: self)
        window.styleMask = [.titled, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = BannerCopy.quitTitle
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(button)?.isHidden = true
        }
        window.isReleasedWhenClosed = false
        window.initialFirstResponder = buttons.last
        return window
    }

    /// Closes the dialog: stops the app-modal session it runs in, or ends the sheet it is on.
    private func close() {
        guard isViewLoaded else {
            return
        }
        if NSApp.modalWindow === window {
            NSApp.stopModal()
            window.orderOut(nil)
        } else if let parent = window.sheetParent {
            parent.endSheet(window)
        }
    }
}

/// One reason of the several-reasons quit dialog: the 13 pt warning glyph as its health line shows it [C36], the
/// sentence in 15 pt `bodyText`, the fix as a small outlined button trailing, and "Don't ask again" under the sentence.
package final class QuitReasonRow: NSView {
    /// The sentence.
    package let sentence: NSTextField
    /// The fix, when the reason has one.
    package let fix: FormButton?
    /// The "Don't ask again" checkbox.
    package let checkbox: QuitCheckbox

    /// A row `width` wide.
    init(sentence text: String, fix: (title: String, target: ClosureButtonTarget)?, width: CGFloat, suppression: String = BannerCopy.dontAskAgain) {
        sentence = FormKit.label(text, font: FormKit.bodyFont, ink: .bodyText, lines: 0)
        self.fix = fix.map { fix in
            let button = FormKit.button(fix.title, style: .smallOutlined, height: 24)
            button.target = fix.target
            button.action = #selector(ClosureButtonTarget.run(_:))
            return button
        }
        checkbox = QuitCheckbox(title: suppression)
        let glyph = FormKit.symbol(.exclamationmarkTriangleFill, size: 13, ink: .bodyText)
        glyph.contentTintColor = FabricColor.color(.fixed(.warningGlyph))
        glyph.hideFromVoiceOver()
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: 10))
        AppKitFormAccessoryRows.installReason(in: self, width: width, glyph: glyph, sentence: sentence, checkbox: checkbox, fix: self.fix)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(text)
    }

    /// Rows are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }
}

/// Slack's checkbox with its words after it, as its dialogs draw "Don't ask me again": `DetailsCheckbox`'s 14 pt square
/// and the words in 15 pt `bodyText` 8 pt after it; a click on the square or the words turns it.
package final class QuitCheckbox: NSView {
    /// The square.
    package let box: DetailsCheckbox
    /// The words.
    package let words: NSTextField
    /// Told after each turn.
    package var onToggle: () -> Void = {}
    /// The pointing hand over the whole control: the square, the gap and the words (B-17).
    package let pointerHand = PointerHand()
    /// The pointer's press on any part of the control: the square shows held, a release inside turns it, a drag off
    /// cancels, as every control does (B-17: the words turned it at mouse-down while the square waited for the release).
    private lazy var press = makePress()

    /// A checkbox reading `title`, off.
    package init(title: String) {
        box = DetailsCheckbox(isOn: false, label: title)
        words = FormKit.label(title, font: FormKit.bodyFont, ink: .bodyText)
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        box.translatesAutoresizingMaskIntoConstraints = false
        box.target = self
        box.action = #selector(boxTurned)
        pointerHand.install(on: self) { [weak self] in self?.box.isEnabled ?? false }
        addSubview(box)
        addSubview(words)
        words.hideFromVoiceOver()
        NSLayoutConstraint.activate([
            box.leadingAnchor.constraint(equalTo: leadingAnchor),
            box.centerYAnchor.constraint(equalTo: centerYAnchor),
            box.widthAnchor.constraint(equalToConstant: DetailsCheckbox.side),
            box.heightAnchor.constraint(equalToConstant: DetailsCheckbox.side),
            words.leadingAnchor.constraint(equalTo: box.trailingAnchor, constant: 8),
            words.trailingAnchor.constraint(equalTo: trailingAnchor),
            words.topAnchor.constraint(equalTo: topAnchor),
            words.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    /// Checkboxes are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Whether it is ticked.
    package var isOn: Bool {
        get { box.isOn }
        set { box.isOn = newValue }
    }

    /// The square, the gap and the words take the pointer as one control; VoiceOver and the keyboard still press the
    /// square itself.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    /// A press on any part holds the square; nothing turns until the release.
    override package func mouseDown(with event: NSEvent) {
        press.mouseDown(event, in: self, enabled: box.isEnabled)
    }

    /// A drag off the control cancels the press.
    override package func mouseDragged(with event: NSEvent) {
        press.mouseDragged(event, in: self)
    }

    /// A release inside turns the square.
    override package func mouseUp(with event: NSEvent) {
        press.mouseUp(event, in: self)
    }

    /// Whether the square shows its held look (tests read it back).
    package var isHeld: Bool {
        press.isPressed
    }

    /// A press that holds the square while down and turns it on a release inside.
    private func makePress() -> PressGesture {
        PressGesture(face: { [weak self] held in self?.box.isHighlighted = held }, action: { [weak self] in self?.turn() })
    }

    /// Turns the square and tells the owner.
    private func turn() {
        box.isOn.toggle()
        box.needsDisplay = true
        onToggle()
    }

    /// The square was turned.
    @objc private func boxTurned() {
        box.needsDisplay = true
        onToggle()
    }
}
