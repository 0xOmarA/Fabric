package import AppKit

/// The full explanation for an unreadable message and the available ways to recover its keys.
package final class MessageExplanationView: NSView {
    /// The C66 explanation card's full width.
    private static let cardWidth: CGFloat = 280
    /// The C66 sentence and controls' inset on every edge.
    private static let padding: CGFloat = 14
    /// The space above the fixes.
    private static let actionGap: CGFloat = 12

    /// Lays out the localized sentence and the app's existing remedy controls.
    package init(sentence: String, font: NSFont, ink: NSColor, buttons: [NSButton]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let inset = Self.padding
        let measure = Self.cardWidth - 2 * inset
        let label = NSTextField(wrappingLabelWithString: sentence)
        label.font = font
        label.textColor = ink
        label.translatesAutoresizingMaskIntoConstraints = false
        label.preferredMaxLayoutWidth = measure
        addSubview(label)
        var constraints = [
            widthAnchor.constraint(equalToConstant: Self.cardWidth),
            label.topAnchor.constraint(equalTo: topAnchor, constant: inset),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
        ]
        if buttons.isEmpty {
            constraints.append(label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset))
        } else {
            let actionGap = TranscriptOverlayMetrics.gap
            let singleRowWidth = buttons.reduce(CGFloat(0)) { $0 + $1.fittingSize.width } + CGFloat(buttons.count - 1) * actionGap
            let actions = NSStackView(views: buttons)
            actions.orientation = singleRowWidth <= measure ? .horizontal : .vertical
            actions.alignment = actions.orientation == .horizontal ? .centerY : .leading
            actions.spacing = actionGap
            actions.translatesAutoresizingMaskIntoConstraints = false
            addSubview(actions)
            constraints += [
                actions.topAnchor.constraint(equalTo: label.bottomAnchor, constant: Self.actionGap),
                actions.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset),
                actions.leadingAnchor.constraint(equalTo: label.leadingAnchor),
                actions.trailingAnchor.constraint(lessThanOrEqualTo: label.trailingAnchor),
            ]
        }
        NSLayoutConstraint.activate(constraints)
    }

    /// The explanation is built in code.
    package required init?(coder: NSCoder) { nil }
}
