package import AppKit
package import FabricRuntime

/// The quit alert (DESIGN.md 3.30.4; PN's `QuitSheetModel`, ES 1.8.11): the system's `NSAlert`, titled "Fabric can't
/// notify you while it's closed". One reason: its sentence as the informative text, its fix leading, Cancel, then Quit
/// Anyway as the default, and the suppression checkbox "Don't ask again". Several reasons: no informative text; the
/// accessory lists one row per reason (its glyph, its sentence, its fix trailing and a "Don't ask again" checkbox
/// under the sentence), and the buttons are Cancel and Quit Anyway. Fabric sets nothing on the alert's window beyond
/// this API (`alertsCarryOnlySystemStyling`).
///
/// ```swift
/// let quit = QuitAlert(model: sheet)
/// quit.alert.beginSheetModal(for: window) { quit.answer($0) }
/// ```
package final class QuitAlert {
    /// The model the alert asks for.
    package let model: QuitSheetModel
    /// The alert.
    package let alert: NSAlert
    /// The reason rows of the several-reasons form.
    package private(set) var rows: [QuitReasonRow] = []
    /// The one reason's code, when there is one reason.
    private let single: String?
    /// Keeps the rows' targets alive.
    private var targets: [ClosureButtonTarget] = []
    /// Ends the alert after a row's fix decided, with the response its runner hands `answer` (which then does nothing,
    /// the model having decided). By default it stops the app-modal session the alert runs in when no main window
    /// shows, or ends the sheet it is on; without it the alert would stay open after the fix, and its Quit Anyway or
    /// Cancel would then carry out the fix instead.
    package var end: @MainActor (NSApplication.ModalResponse) -> Void

    /// The response a row's fix ends the alert with.
    package static let rowFixResponse = NSApplication.ModalResponse.alertThirdButtonReturn

    /// The accessory's width.
    package static let accessoryWidth: CGFloat = 360

    /// The alert of `model`'s reasons.
    package init(model: QuitSheetModel) {
        self.model = model
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = BannerCopy.quitTitle
        self.alert = alert
        end = { [weak alert] response in
            guard let window = alert?.window else {
                return
            }
            if NSApp.modalWindow === window {
                NSApp.stopModal(withCode: response)
            } else if let parent = window.sheetParent {
                parent.endSheet(window, returnCode: response)
            }
        }
        let reasons: [QuitReason] = if case .asking(let content) = model.state { content.reasons } else { [] }
        let unreadable = if case .asking(let content) = model.state { content.accountsUnreadable } else { false }
        single = reasons.count == 1 ? reasons[0].code : nil
        alert.addButton(withTitle: BannerCopy.quitAnyway)
        alert.addButton(withTitle: BannerCopy.quitCancel)
        if reasons.count == 1, let reason = reasons.first {
            alert.informativeText = Self.informative([Self.sentence(of: reason)], unreadable: unreadable)
            if let fix = Self.fixTitle(of: reason.problem) {
                alert.addButton(withTitle: fix)
            }
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = BannerCopy.dontAskAgain
        } else {
            alert.informativeText = Self.informative([], unreadable: unreadable)
            alert.accessoryView = accessory(for: reasons)
        }
    }

    /// The informative text: `sentences`, then, while the list of accounts cannot be read, the sentence that says the
    /// reasons are those of the accounts read last.
    static func informative(_ sentences: [String], unreadable: Bool) -> String {
        (sentences + (unreadable ? [BannerCopy.quitAccountsUnreadable] : [])).joined(separator: " ")
    }

    /// The sentence of `reason`; with several accounts, the user IDs it concerns.
    static func sentence(of reason: QuitReason) -> String {
        let sentence = BannerCopy.delivery(reason.problem)
        guard reason.accounts.count > 1 else {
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

    /// Carries out the alert's answer: Quit Anyway (with the suppression checkbox's tick), Cancel, or the one reason's
    /// fix.
    package func answer(_ response: NSApplication.ModalResponse) {
        guard case .asking = model.state else {
            return
        }
        switch response {
        case .alertFirstButtonReturn:
            if let single, alert.suppressionButton?.state == .on, case .asking(let content) = model.state,
                content.reasons.first(where: { $0.code == single })?.dontAskAgain == false
            {
                model.toggleDontAskAgain(code: single)
            }
            model.quitAnyway()
        case .alertThirdButtonReturn:
            if let single {
                model.fix(code: single)
            }
        default:
            model.cancel()
        }
    }

    /// One row per reason, stacked top to bottom with 12 pt between them.
    private func accessory(for reasons: [QuitReason]) -> NSView {
        let model = model
        rows = reasons.map { reason in
            let fix = Self.fixTitle(of: reason.problem).map { title in
                let target = ClosureButtonTarget { [weak self] in
                    model.fix(code: reason.code)
                    self?.end(Self.rowFixResponse)
                }
                targets.append(target)
                return (title, target)
            }
            let toggle = ClosureButtonTarget { model.toggleDontAskAgain(code: reason.code) }
            targets.append(toggle)
            return QuitReasonRow(sentence: Self.sentence(of: reason), fix: fix, toggle: toggle, width: Self.accessoryWidth)
        }
        let container = FlippedClearView(frame: CGRect(x: 0, y: 0, width: Self.accessoryWidth, height: 10))
        var y: CGFloat = 0
        for row in rows {
            row.frame.origin = CGPoint(x: 0, y: y)
            container.addSubview(row)
            y += row.frame.height + 12
        }
        container.frame.size.height = max(y - 12, 0)
        return container
    }
}

/// One reason of the several-reasons quit alert: the 13 pt warning glyph as its health line shows it [C36], the
/// sentence in 13/18 `bodyText`, the fix as a small push button trailing, and "Don't ask again" under the sentence.
package final class QuitReasonRow: NSView {
    /// The sentence.
    package let sentence: NSTextField
    /// The fix, when the reason has one.
    package let fix: NSButton?
    /// The "Don't ask again" checkbox.
    package let checkbox: NSButton

    /// A row `width` wide.
    init(sentence text: String, fix: (title: String, target: ClosureButtonTarget)?, toggle: ClosureButtonTarget, width: CGFloat) {
        sentence = stateLabel(text, role: .emptyBody, colour: .fixed(.bodyText), appearance: .light, lines: 0, alignment: .natural)
        self.fix = fix.map { fix in
            let button = NSButton(title: fix.title, target: fix.target, action: #selector(ClosureButtonTarget.run(_:)))
            button.bezelStyle = .push
            button.controlSize = .small
            button.font = NSFont.systemFont(ofSize: NSFont.systemFontSize(for: .small))
            button.keyEquivalent = ""
            button.sizeToFit()
            return button
        }
        checkbox = NSButton(checkboxWithTitle: BannerCopy.dontAskAgain, target: toggle, action: #selector(ClosureButtonTarget.run(_:)))
        checkbox.controlSize = .small
        checkbox.font = NSFont.systemFont(ofSize: NSFont.systemFontSize(for: .small))
        checkbox.sizeToFit()
        let glyph = NSImageView(image: FabricSymbol.image(SymbolUse(.exclamationmarkTriangleFill, 13)) ?? NSImage())
        glyph.contentTintColor = FabricColor.color(.fixed(.warningGlyph))
        glyph.setAccessibilityElement(false)
        super.init(frame: CGRect(x: 0, y: 0, width: width, height: 10))
        let fixWidth = self.fix.map { $0.frame.width + 8 } ?? 0
        let textX: CGFloat = 22
        let textWidth = width - textX - fixWidth
        let textHeight = sentence.sizeThatFits(CGSize(width: textWidth, height: CGFloat.greatestFiniteMagnitude)).height.rounded(.up)
        sentence.frame = CGRect(x: textX, y: 0, width: textWidth, height: textHeight)
        let glyphSize = glyph.fittingSize
        glyph.frame = CGRect(x: 0, y: 2, width: glyphSize.width, height: glyphSize.height)
        if let button = self.fix {
            button.frame.origin = CGPoint(x: width - button.frame.width, y: -2)
            addSubview(button)
        }
        checkbox.frame.origin = CGPoint(x: textX - 2, y: sentence.frame.maxY + 4)
        frame.size.height = checkbox.frame.maxY
        for view in [glyph, sentence, checkbox] {
            addSubview(view)
        }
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
