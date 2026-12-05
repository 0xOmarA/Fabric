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
    package static let roomNameHelpGap: CGFloat = 2
    /// The measured gap between two lines of room creation help.
    package static let roomNameHelpPitch: CGFloat = 18.5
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

    /// Gives the native field that opens the field editor its full height before it takes focus.
    package static func installMultilineHeight(in box: NSView, field: NSView, lines: Int) {
        NSLayoutConstraint.activate([
            box.heightAnchor.constraint(equalToConstant: CGFloat(lines) * multilinePitch + 2 * multilineInset),
            field.topAnchor.constraint(equalTo: box.topAnchor, constant: multilineInset),
            field.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -multilineInset),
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
            installMultilineHeight(in: surface, field: field, lines: lines)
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
        body: NSStackView, titleGap: CGFloat, notice: NSView?, leading: NSView?, actions: [NSView], height: CGFloat? = nil
    ) -> NSLayoutConstraint {
        let header = column([title] + [subtitle].compactMap { $0 }, spacing: subtitleGap)
        let footer = makeFooter(leading: leading, actions: actions)
        let stack = column([header, body] + [notice].compactMap { $0 } + [footer], spacing: noticeGap)
        stack.setCustomSpacing(footerGap, after: notice ?? body)
        stack.setCustomSpacing(body.arrangedSubviews.isEmpty ? 0 : titleGap, after: header)
        close.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        surface.addSubview(close)
        let widthConstraint = surface.widthAnchor.constraint(equalToConstant: width)
        NSLayoutConstraint.activate([
            widthConstraint,
            stack.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: inset),
            stack.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -inset),
            stack.topAnchor.constraint(equalTo: surface.topAnchor, constant: inset),
            stack.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -inset),
            header.trailingAnchor.constraint(lessThanOrEqualTo: stack.trailingAnchor, constant: -headerClearance),
            body.widthAnchor.constraint(equalTo: stack.widthAnchor),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor),
            close.widthAnchor.constraint(equalToConstant: closeTarget),
            close.heightAnchor.constraint(equalToConstant: closeTarget),
            close.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -inset + closeOverhang),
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
