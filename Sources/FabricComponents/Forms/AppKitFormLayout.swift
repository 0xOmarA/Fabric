package import AppKit

/// AppKit form stacks and sheet fitting. Callers supply their styled labels, actions and body views.
@MainActor
package enum AppKitFormLayout {
    /// Space between the sheet heading and the subtitle in C67.
    private static let subtitleGap: CGFloat = 2
    /// An edge reserved for the close control beside the header.
    private static let headerClearance: CGFloat = 32
    /// The square close hit target.
    package static var closeTarget: CGFloat { SheetShellMetrics.closeTarget }
    /// How far the close target sits outside the content column.
    private static let closeOverhang: CGFloat = 6
    /// Space between body and refusal.
    private static let noticeGap: CGFloat = 20
    /// Space after the body or refusal and before the actions.
    package static let footerGap: CGFloat = 24
    /// Distance between footer actions in reading order.
    package static let actionGap: CGFloat = 10

    /// The room creation field's help begins close to its input.
    package static let roomNameHelpGap: CGFloat = 3
    /// The measured gap between two lines of room creation help.
    package static let roomNameHelpPitch: CGFloat = 18
    /// The distance among the recipient field, its suggestions and hints.
    package static let fieldBodyGap: CGFloat = 8
    /// The space between consecutive entries of a form's scrolling list.
    package static let listEntryGap: CGFloat = 8

    /// Keeps the room creation hint on its measured line pitch.
    package static func applyRoomNameHelpPitch(to label: NSTextField) {
        guard let font = label.font, let ink = label.textColor else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = roomNameHelpPitch
        paragraph.maximumLineHeight = roomNameHelpPitch
        paragraph.lineBreakMode = .byWordWrapping
        label.attributedStringValue = NSAttributedString(
            string: label.stringValue, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph]
        )
    }

    /// The pitch of an 18 pt wrapping input.
    private static let multilinePitch: CGFloat = 24
    /// The space above and below the full multiline editor.
    private static let multilineInset: CGFloat = 10

    /// AppKit's borderless wrapping field editor paints beyond the alignment rectangle.
    private static let editorOverhang: CGFloat = 2

    /// Gives the native field that opens the field editor its full height before it takes focus.
    private static func installMultilineHeight(in box: NSView, field: NSTextField, font: NSFont, lines: Int) {
        // A field editor scrolls by its font's line height. Fit whole lines at both ends
        // while keeping the outside of the box on the form's 24 pt spacing.
        let pitch = min(multilinePitch, NSLayoutManager().defaultLineHeight(for: font))
        let inset = multilineInset + editorOverhang + CGFloat(lines) * (multilinePitch - pitch) / 2
        NSLayoutConstraint.activate([
            box.heightAnchor.constraint(equalToConstant: CGFloat(lines) * multilinePitch + 2 * multilineInset),
            field.topAnchor.constraint(equalTo: box.topAnchor, constant: inset),
            field.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -inset),
        ])
    }

    /// The standard room sheet input's height.
    package static let sheetFieldHeight: CGFloat = 45.5
    /// Gap after the field's optional leading symbol.
    private static let fieldIconGap: CGFloat = 8

    /// Sets up the native editor and fits the field in its plate; `iconGap` replaces the gap after the leading symbol.
    package static func installField(
        in surface: AppKitFormSurface, field: NSTextField, placeholder: String, font: NSFont,
        textColour: NSColor, placeholderColour: NSColor, icon: NSImageView?, iconGap: CGFloat? = nil, lines: Int, height: CGFloat
    ) {
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = font
        field.textColor = textColour
        field.placeholderAttributedString = NSAttributedString(
            string: placeholder, attributes: [.font: font, .foregroundColor: placeholderColour])
        field.setAccessibilityLabel(placeholder)
        field.cell?.setAccessibilityLabel(placeholder)
        field.cell?.sendsActionOnEndEditing = false
        field.translatesAutoresizingMaskIntoConstraints = false
        field.cell?.wraps = lines > 1
        field.cell?.isScrollable = lines <= 1
        if lines > 1 {
            field.maximumNumberOfLines = 0
        } else {
            field.cell?.usesSingleLineMode = true
        }
        surface.reserveHaloRoom()
        surface.addSubview(field)
        let inset = TextFieldChromeVariant.inset
        var leadingAnchor = surface.leadingAnchor
        var leadingInset = inset
        if let icon {
            surface.addSubview(icon)
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: inset),
                icon.centerYAnchor.constraint(equalTo: surface.topAnchor, constant: lines > 1 ? multilineInset + multilinePitch / 2 : height / 2),
            ])
            leadingAnchor = icon.trailingAnchor
            leadingInset = iconGap ?? fieldIconGap
        }
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: leadingInset),
            field.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -inset),
        ])
        if lines > 1 {
            installMultilineHeight(in: surface, field: field, font: font, lines: lines)
        } else if field.cell is SetupLineTextCell {
            // A field that draws its text and placeholder on the field editor's line (a sheet's one-line field) has that
            // line, and its insertion point, in the middle of the box (C-436): AppKit's own cell, centred by its frame,
            // drew a sheet's placeholder up to 4.4 pt above it.
            NSLayoutConstraint.activate([
                surface.heightAnchor.constraint(equalToConstant: height),
                field.topAnchor.constraint(equalTo: surface.topAnchor, constant: SetupEditorLine.top(of: font, secure: false, middle: height / 2)),
                field.heightAnchor.constraint(equalToConstant: SetupEditorLine.height(of: font)),
            ])
        } else {
            NSLayoutConstraint.activate([
                surface.heightAnchor.constraint(equalToConstant: height),
                field.centerYAnchor.constraint(equalTo: surface.centerYAnchor),
            ])
        }
    }

    /// Makes the flipped sheet root that routes Escape to the current cancellation action.
    package static func sheetContainer(cancel: @escaping () -> Void) -> NSView {
        SheetContainerView(cancel: cancel)
    }

    /// A vertical stack whose children align at the leading edge.
    package static func column(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }

    /// A field and the accessory that adjusts its value, sharing one input row.
    package static func inputRow(field: NSView, accessory: NSView) -> NSStackView {
        let row = NSStackView(views: [field, accessory])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }

    /// Arranges the title, close, body, notice and footer on a sheet surface of the requested width.
    @discardableResult
    package static func installSheet(
        in surface: NSView, width: CGFloat, inset: CGFloat, title: NSView, subtitle: NSView?, close: NSView,
        body: NSStackView, titleGap: CGFloat, notice: NSView?, leading: NSView?, actions: [NSView], height: CGFloat? = nil, dialog: Bool = false
    ) -> NSLayoutConstraint {
        let header = column([title] + [subtitle].compactMap { $0 }, spacing: subtitleGap)
        let footer = makeFooter(leading: leading, actions: actions)
        footer.spacing = dialog ? Dialog.actionGap : actionGap
        let stack = column([header, body] + [notice].compactMap { $0 } + [footer], spacing: noticeGap)
        stack.setCustomSpacing(dialog ? Dialog.footerGap : footerGap, after: notice ?? body)
        stack.setCustomSpacing(body.arrangedSubviews.isEmpty ? 0 : dialog ? Dialog.titleGap : titleGap, after: header)
        close.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        surface.addSubview(close)
        let widthConstraint = surface.widthAnchor.constraint(equalToConstant: width)
        NSLayoutConstraint.activate([
            widthConstraint,
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -inset),
            stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: dialog ? Dialog.titleTop : inset),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: dialog ? -Dialog.bottom : -inset),
            header.trailingAnchor.constraint(lessThanOrEqualTo: stack.trailingAnchor, constant: -headerClearance),
            body.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor),
            close.widthAnchor.constraint(equalToConstant: dialog ? Dialog.closeSide : closeTarget),
            close.heightAnchor.constraint(equalToConstant: dialog ? Dialog.closeSide : closeTarget),
            close.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: dialog ? -Dialog.closeInset : -inset + closeOverhang),
            centreClose(close, on: title),
        ])
        if let height {
            surface.heightAnchor.constraint(equalToConstant: height).isActive = true
        }
        if let notice {
            notice.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
        }
        for view in body.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        }
        return widthConstraint
    }

    /// Slack's dialog anatomy (`c-dialog`), which its confirmations and Add link share: the title's top, the close
    /// target and the footer.
    package enum Dialog {
        /// The title line's top.
        package static let titleTop: CGFloat = 20.5
        /// The space from the title line to the body.
        package static let titleGap: CGFloat = 22.5
        /// The close target's side.
        package static let closeSide: CGFloat = 36
        /// The close target's distance from the trailing edge.
        package static let closeInset: CGFloat = 16
        /// The space after the body and before the actions.
        package static let footerGap: CGFloat = 20
        /// The space under the actions.
        package static let bottom: CGFloat = 20
        /// The space between footer actions.
        package static let actionGap: CGFloat = 12
    }

    /// Slack's modal anatomy (`c-sk-modal`): sides, header, close target and footer.
    package enum Modal {
        /// The side inset of the header, body and footer.
        package static let side: CGFloat = 28
        /// The header's least height.
        package static let headerMinimum: CGFloat = 70
        /// The space above and below the title block.
        package static let headerPadding: CGFloat = 20
        /// The title block's trailing room for the close target.
        package static let titleTrailing: CGFloat = 76
        /// The close target's side.
        package static let closeSide: CGFloat = 36
        /// The close target's distance from the top and trailing edges.
        package static let closeInset: CGFloat = 20
        /// The footer's height.
        package static let footerHeight: CGFloat = 84
        /// The space between footer buttons.
        package static let actionGap: CGFloat = 12
        /// The space between the body and a notice above the footer.
        package static let noticeGap: CGFloat = 20
        /// The overlay's room above a modal, which it centres in what is left.
        package static let overlayTop: CGFloat = 41
        /// The overlay's room on a modal's other sides.
        package static let overlaySide: CGFloat = 28
        /// The modal's shadow: how far it drops, its CSS blur and its black's opacity.
        package static let shadowDrop: CGFloat = 18
        package static let shadowBlur: CGFloat = 48
        package static let shadowOpacity: CGFloat = 0.35
    }

    /// Lays a sheet out in Slack's modal anatomy, its title lines in CSS line boxes and the footer at the bottom.
    @discardableResult
    package static func installModal(
        in surface: NSView, width: CGFloat, title: NSView, titleLine: CGFloat, subtitle: NSView?, subtitleLine: CGFloat, close: NSView,
        body: NSStackView, bodyOffset: CGFloat, notice: NSView?, leading: NSView?, actions: [NSView], height: CGFloat?
    ) -> NSLayoutConstraint {
        let titleBox = lineBox(title, height: titleLine)
        let block = column([titleBox] + [subtitle.map { lineBox($0, height: subtitleLine) }].compactMap { $0 }, spacing: 0)
        let header = NSLayoutGuide()
        surface.addLayoutGuide(header)
        let footer = makeFooter(leading: leading, actions: actions)
        footer.spacing = Modal.actionGap
        let lower = notice.map { column([body, $0], spacing: Modal.noticeGap) } ?? body
        close.translatesAutoresizingMaskIntoConstraints = false
        for view in [block, lower, footer, close] { surface.addSubview(view) }
        let widthConstraint = surface.widthAnchor.constraint(equalToConstant: width)
        let snug = header.heightAnchor.constraint(equalToConstant: 0)
        snug.priority = .defaultLow
        NSLayoutConstraint.activate([
            widthConstraint, snug,
            header.topAnchor.constraint(equalTo: surface.topAnchor),
            header.leadingAnchor.constraint(equalTo: surface.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: Modal.headerMinimum),
            header.heightAnchor.constraint(greaterThanOrEqualTo: block.heightAnchor, constant: 2 * Modal.headerPadding),
            block.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            block.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: Modal.side),
            block.trailingAnchor.constraint(lessThanOrEqualTo: surface.trailingAnchor, constant: -Modal.titleTrailing),
            close.widthAnchor.constraint(equalToConstant: Modal.closeSide),
            close.heightAnchor.constraint(equalToConstant: Modal.closeSide),
            close.topAnchor.constraint(equalTo: surface.topAnchor, constant: Modal.closeInset),
            close.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -Modal.closeInset),
            lower.topAnchor.constraint(equalTo: header.bottomAnchor, constant: bodyOffset),
            lower.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: Modal.side),
            lower.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -Modal.side),
            lower.bottomAnchor.constraint(equalTo: footer.topAnchor),
            body.widthAnchor.constraint(equalTo: lower.widthAnchor),
            footer.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: Modal.side),
            footer.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -Modal.side),
            footer.heightAnchor.constraint(equalToConstant: Modal.footerHeight),
            footer.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
        ])
        if let height {
            surface.heightAnchor.constraint(equalToConstant: height).isActive = true
        }
        if let notice {
            notice.widthAnchor.constraint(lessThanOrEqualTo: lower.widthAnchor).isActive = true
        }
        for view in body.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        }
        return widthConstraint
    }

    /// `view` centred in a box `height` tall (taller when the view wraps past it), as a CSS line box holds its text.
    private static func lineBox(_ view: NSView, height: CGFloat) -> NSView {
        let box = NSView()
        box.translatesAutoresizingMaskIntoConstraints = false
        view.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(view)
        let pad = max(0, (height - view.fittingSize.height) / 2)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            view.topAnchor.constraint(equalTo: box.topAnchor, constant: pad),
            view.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -pad),
        ])
        return box
    }

    /// Aligns the close control with the title's centre line.
    package static func centreClose(_ close: NSView, on title: NSView) -> NSLayoutConstraint {
        close.centerYAnchor.constraint(equalTo: title.centerYAnchor)
    }

    /// Pins a step at the leading edge and leaves the actions together at the trailing edge.
    private static func makeFooter(leading: NSView?, actions: [NSView]) -> NSStackView {
        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = actionGap
        footer.translatesAutoresizingMaskIntoConstraints = false
        if let leading {
            footer.addArrangedSubview(leading)
        }
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footer.addArrangedSubview(spacer)
        for action in actions {
            footer.addArrangedSubview(action)
        }
        return footer
    }

    /// The footer progress line fits the shared sign and sentence above the actions.
    package static func submissionProgress(indicator: NSView, sentence: NSView) -> NSStackView {
        indicator.translatesAutoresizingMaskIntoConstraints = false
        sentence.translatesAutoresizingMaskIntoConstraints = false
        let line = NSStackView(views: [indicator, sentence])
        line.orientation = .horizontal
        line.alignment = .centerY
        line.spacing = 8
        line.translatesAutoresizingMaskIntoConstraints = false
        return line
    }

    /// Places the progress sign in the existing primary action while preserving its spoken title.
    package static func installPendingIndicator(_ indicator: NSView, in action: NSButton, label: String) {
        action.title = ""
        action.setAccessibilityLabel(label)
        action.cell?.setAccessibilityLabel(label)
        action.toolTip = label
        indicator.translatesAutoresizingMaskIntoConstraints = false
        action.addSubview(indicator)
        let side = FormFeedbackStyle.progressSide
        NSLayoutConstraint.activate([
            indicator.widthAnchor.constraint(equalToConstant: side),
            indicator.heightAnchor.constraint(equalToConstant: side),
            indicator.centerXAnchor.constraint(equalTo: action.centerXAnchor),
            indicator.centerYAnchor.constraint(equalTo: action.centerYAnchor),
        ])
    }

    /// Publishes a fitting size only when the current body asks for a different one.
    package static func publishSize(of sheet: NSView, to controller: NSViewController) {
        let size = sheet.fittingSize
        if size != controller.preferredContentSize {
            controller.preferredContentSize = size
        }
    }
}

/// The sheet controller's root view, which answers Escape with the controller's cancel.
private final class SheetContainerView: NSView {
    /// What Escape does.
    let cancel: () -> Void

    /// Supplies the owning controller's cancellation action.
    init(cancel: @escaping () -> Void) {
        self.cancel = cancel
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
    }

    /// The sheet host is built in code.
    required init?(coder: NSCoder) { nil }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// Escape cancels the sheet.
    override func cancelOperation(_ sender: Any?) {
        cancel()
    }
}
