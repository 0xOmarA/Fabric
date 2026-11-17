package import AppKit
package import FabricPresentation
internal import FabricStrings

/// What Why? on an unreadable message shows (DESIGN 3.8.3, [C66]): the full sentence of why the message cannot be read,
/// and under it the one fix where the account has one (Restore from Recovery Key… or Verify This Mac…, which open
/// Settings › Privacy & security). Nothing is sent and nothing changes for anyone by opening it.
///
/// ```swift
/// let why = UnreadableWhy(item, context: context)   // nil for a row that is not an unreadable message
/// ```
nonisolated package struct UnreadableWhy: Sendable, Equatable {
    /// The full sentence.
    package let sentence: String
    /// The one fix, if the account has one.
    package let fix: UnreadableFix?

    /// What Why? shows from its parts.
    package init(sentence: String, fix: UnreadableFix?) {
        self.sentence = sentence
        self.fix = fix
    }

    /// What Why? on `item` shows with `context`'s remedies; nil when `item` is not an unreadable message.
    package init?(_ item: TimelineItem, context: TimelineRowContext) {
        guard case .undecryptable(_, let reason) = item.content else {
            return nil
        }
        sentence = UndecryptableText.sentence(of: reason, remedies: context.remedies)
        fix = UndecryptableText.fix(of: reason, remedies: context.remedies)
    }
}

/// The popover's content: the sentence in 13 pt `bodyText`, 280 pt wide, and the fix's button under it, 16 pt in from
/// the card's edges. Escape closes it.
package final class UnreadableWhyController: NSViewController {
    /// What it shows.
    package let why: UnreadableWhy
    /// Runs the fix (it opens Settings › Privacy & security).
    private let onFix: () -> Void
    /// Closes the popover.
    package var dismiss: (() -> Void)?

    /// A popover showing `why` whose fix runs `onFix`.
    package init(_ why: UnreadableWhy, onFix: @escaping () -> Void) {
        self.why = why
        self.onFix = onFix
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The sentence over the fix.
    override package func loadView() {
        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(wrappingLabelWithString: why.sentence)
        label.font = FabricFont.font(.bannerBody)
        label.textColor = FabricColor.color(.bodyText)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.preferredMaxLayoutWidth = 280
        root.addSubview(label)
        var constraints = [
            root.widthAnchor.constraint(equalToConstant: 312),
            label.topAnchor.constraint(equalTo: root.topAnchor, constant: 16),
            label.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
        ]
        if let fix = why.fix {
            let button = FormKit.dialogButton(fix.title, style: .outlined)
            button.target = self
            button.action = #selector(fixPressed)
            button.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(button)
            constraints += [
                button.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 12),
                button.leadingAnchor.constraint(equalTo: label.leadingAnchor),
                button.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            ]
        } else {
            constraints.append(label.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16))
        }
        NSLayoutConstraint.activate(constraints)
        view = root
    }

    /// The fix was pressed: it runs and the popover closes.
    @objc private func fixPressed() {
        onFix()
        dismiss?()
    }

    /// Escape closes the popover.
    override package func cancelOperation(_ sender: Any?) {
        dismiss?()
    }
}
