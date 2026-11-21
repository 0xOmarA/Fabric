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
    private static let actionGap: CGFloat = 10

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
    package static func installSheet(
        in surface: NSView, width: CGFloat, inset: CGFloat, title: NSView, subtitle: NSView?, close: NSView,
        body: NSStackView, titleGap: CGFloat, notice: NSView?, leading: NSView?, actions: [NSView]
    ) {
        let header = column([title] + [subtitle].compactMap { $0 }, spacing: subtitleGap)
        let footer = makeFooter(leading: leading, actions: actions)
        let stack = column([header, body] + [notice].compactMap { $0 } + [footer], spacing: noticeGap)
        stack.setCustomSpacing(footerGap, after: notice ?? body)
        stack.setCustomSpacing(body.arrangedSubviews.isEmpty ? 0 : titleGap, after: header)
        close.translatesAutoresizingMaskIntoConstraints = false
        surface.addSubview(stack)
        surface.addSubview(close)
        NSLayoutConstraint.activate([
            surface.widthAnchor.constraint(equalToConstant: width),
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
            close.centerYAnchor.constraint(equalTo: title.centerYAnchor),
        ])
        if let notice {
            notice.widthAnchor.constraint(lessThanOrEqualTo: stack.widthAnchor).isActive = true
        }
        for view in body.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true
        }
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

    /// Publishes a fitting size only when the current body asks for a different one.
    package static func publishSize(of sheet: NSView, to controller: NSViewController) {
        let size = sheet.fittingSize
        if size != controller.preferredContentSize {
            controller.preferredContentSize = size
        }
    }
}
