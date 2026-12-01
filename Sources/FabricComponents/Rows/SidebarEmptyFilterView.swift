package import AppKit

/// C38's short list state, with the optional command for its current scope.
package final class SidebarEmptyFilterView: ContentStateView {
    /// An action the host can offer in the chosen scope.
    package struct Command {
        /// The visible words in the list's text role.
        package let title: NSAttributedString
        /// How the command sits below the empty message.
        package let kind: Kind
        /// The command invoked by the native button.
        package let perform: () -> Void

        /// Supplies a command from the current account's capabilities.
        package init(title: NSAttributedString, kind: Kind, perform: @escaping () -> Void) {
            self.title = title
            self.kind = kind
            self.perform = perform
        }

        /// Uses the native push bezel with the host's action typography.
        package init(pushTitle: String, font: NSFont? = nil, perform: @escaping () -> Void) {
            let attributes = font.map { [NSAttributedString.Key.font: $0] }
            self.init(title: NSAttributedString(string: pushTitle, attributes: attributes), kind: .push, perform: perform)
        }

        /// The native control treatments used in the short list state.
        package enum Kind: Equatable {
            /// A push button, as for New Message in DMs.
            case push
            /// A borderless row opening the space's unjoined conversations.
            case joinableRooms
        }
    }

    /// The optional native command below the message.
    package let button: NSButton?
    /// Keeps the button's target alive for the placement.
    private let target: Target?

    /// Shows a short message and, when available, a way to act on it.
    package init(heading: NSAttributedString, command: Command?, buttonAppearance: NSAppearance?, wrapsHeading: Bool = false) {
        let label: NSTextField
        if wrapsHeading {
            label = ContentStateView.makeLabel(heading, lines: 0)
        } else {
            label = NSTextField(labelWithString: heading.string)
            label.attributedStringValue = heading
            label.maximumNumberOfLines = 1
            // The host's paragraph style wraps, and it outranks the label's own break mode. Wrapping with a truncated last
            // line agrees with it and still ends a long scope name with an ellipsis instead of dropping its last words.
            label.lineBreakMode = .byWordWrapping
            label.cell?.truncatesLastVisibleLine = true
        }
        label.toolTip = heading.string
        if let command {
            let target = Target(command.perform)
            let button = NSButton(title: command.title.string, target: target, action: #selector(Target.run(_:)))
            button.attributedTitle = command.title
            button.controlSize = .small
            button.bezelStyle = .push
            button.isBordered = command.kind == .push
            if command.kind == .joinableRooms {
                button.cell?.wraps = true
                button.lineBreakMode = .byWordWrapping
            }
            button.appearance = buttonAppearance
            button.toolTip = command.title.string
            button.sizeToFit()
            self.target = target
            self.button = button
        } else {
            target = nil
            button = nil
        }
        super.init(placement: .sidebar, spokenText: heading.string, heading: label, actions: [button].compactMap { $0 })
    }

    /// Empty states are built from scope data.
    package required init?(coder: NSCoder) { nil }

    /// Fits a scope command within the available text measure, including wrapped lines.
    package override func layout() {
        super.layout()
        guard let button else { return }
        let measure = max(bounds.width - 2 * Self.sidebarInset, 0)
        if button.frame.width > measure {
            let caption = button.attributedTitle.boundingRect(
                with: CGSize(width: max(measure - 4, 1), height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading])
            let height = button.isBordered ? button.frame.height : max(button.frame.height, ceil(caption.height) + 4)
            button.frame = CGRect(x: Self.sidebarInset, y: button.frame.minY, width: measure, height: height)
        }
    }

    /// Holds the action of the native button.
    private final class Target: NSObject {
        /// The host's command.
        private let performCommand: () -> Void

        /// Stores the command for the button's lifetime.
        init(_ perform: @escaping () -> Void) { performCommand = perform }

        /// Dispatches the native activation.
        @objc func run(_ sender: Any?) { performCommand() }
    }
}
