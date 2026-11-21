package import AppKit

/// C38's short list state, with the optional command for its current scope.
package final class SidebarEmptyFilterView: ContentStateView {
    package struct Command {
        package let title: NSAttributedString
        package let kind: Kind
        package let perform: () -> Void

        package init(title: NSAttributedString, kind: Kind, perform: @escaping () -> Void) {
            self.title = title
            self.kind = kind
            self.perform = perform
        }

        package enum Kind: Equatable {
            case push
            case joinableRooms
        }
    }

    package let button: NSButton?
    private let target: Target?

    package init(heading: NSAttributedString, command: Command?, buttonAppearance: NSAppearance?) {
        let label = NSTextField(labelWithString: heading.string)
        label.attributedStringValue = heading
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = heading.string
        if let command {
            let target = Target(command.perform)
            let button = NSButton(title: command.title.string, target: target, action: #selector(Target.run(_:)))
            button.attributedTitle = command.title
            button.controlSize = .small
            button.bezelStyle = .push
            button.isBordered = command.kind == .push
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

    package required init?(coder: NSCoder) { nil }

    package override func layout() {
        super.layout()
        guard let button else { return }
        let measure = max(bounds.width - 2 * Self.sidebarInset, 0)
        if button.frame.width > measure {
            button.frame = CGRect(x: Self.sidebarInset, y: button.frame.minY, width: measure, height: button.frame.height)
        }
    }

    private final class Target: NSObject {
        private let performCommand: () -> Void

        init(_ perform: @escaping () -> Void) { performCommand = perform }

        @objc func run(_ sender: Any?) { performCommand() }
    }
}
