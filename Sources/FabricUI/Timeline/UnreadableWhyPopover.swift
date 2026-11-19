package import AppKit
package import FabricPresentation
internal import FabricStrings

/// What Why? on an unreadable message shows (DESIGN 3.8.3, [C66]): the full sentence of why the message cannot be read,
/// and under it the fixes the account has (Restore from Recovery Key…, Verify This Mac…, or for an account without key
/// storage Import Keys… and Set Up Recovery…), each opening Settings › Privacy & security, where it is carried out. Nothing is sent and nothing changes for anyone by opening it.
///
/// ```swift
/// let why = UnreadableWhy(item, context: context)   // nil for a row that is not an unreadable message
/// ```
nonisolated package struct UnreadableWhy: Sendable, Equatable {
    /// The full sentence.
    package let sentence: String
    /// The fixes the account has, the first first: none, one, or Import Keys… and Set Up Recovery… for an account
    /// without key storage.
    package let fixes: [UnreadableFix]

    /// What Why? shows from its parts.
    package init(sentence: String, fixes: [UnreadableFix]) {
        self.sentence = sentence
        self.fixes = fixes
    }

    /// The first fix, if any.
    package var fix: UnreadableFix? {
        fixes.first
    }

    /// What Why? on `item` shows with `context`'s remedies; nil when `item` is not an unreadable message.
    package init?(_ item: TimelineItem, context: TimelineRowContext) {
        guard case .undecryptable(_, let reason) = item.content else {
            return nil
        }
        sentence = UndecryptableText.sentence(of: reason, remedies: context.remedies)
        fixes = UndecryptableText.fixes(of: reason, remedies: context.remedies)
    }
}

/// The popover's content: the sentence in 13 pt `bodyText`, 280 pt wide, and the fix's button under it, 16 pt in from
/// the card's edges. Escape closes it.
package final class UnreadableWhyController: NSViewController {
    /// What it shows.
    package let why: UnreadableWhy
    /// Runs the fix pressed (its sheet opens over the window).
    private let onFix: (UnreadableFix) -> Void
    /// Closes the popover.
    package var dismiss: (() -> Void)?

    /// A popover showing `why` whose fixes run `onFix`.
    package init(_ why: UnreadableWhy, onFix: @escaping (UnreadableFix) -> Void) {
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
        var previous: NSView?
        for (index, fix) in why.fixes.enumerated() {
            let button = FormKit.dialogButton(fix.title, style: .outlined)
            button.tag = index
            button.target = self
            button.action = #selector(fixPressed)
            button.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(button)
            constraints += [
                button.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 12),
                button.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
                previous.map { button.leadingAnchor.constraint(equalTo: $0.trailingAnchor, constant: 8) }
                    ?? button.leadingAnchor.constraint(equalTo: label.leadingAnchor),
            ]
            previous = button
        }
        if why.fixes.isEmpty {
            constraints.append(label.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16))
        }
        NSLayoutConstraint.activate(constraints)
        view = root
    }

    /// The fix was pressed: it runs and the popover closes.
    @objc private func fixPressed(_ sender: NSButton) {
        guard why.fixes.indices.contains(sender.tag) else {
            return
        }
        press(why.fixes[sender.tag])
    }

    /// Runs `fix` as its button does and closes the popover (tests press it here).
    package func press(_ fix: UnreadableFix) {
        onFix(fix)
        dismiss?()
    }

    /// Escape closes the popover.
    override package func cancelOperation(_ sender: Any?) {
        dismiss?()
    }
}
