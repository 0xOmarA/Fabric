package import AppKit

/// The solid, contiguous actions exposed when a conversation slides across its row.
package final class RowSwipeActionsView: NSView {
    /// A command with measured text and optional glyph, its surface and its native activation.
    package struct Action {
        /// Title read and drawn by the native button.
        let title: String
        /// The optional icon shown before the title.
        let image: NSImage?
        /// The command's full-height background and title ink.
        let fill: NSColor
        /// The title and icon colour over the solid background.
        let ink: NSColor
        /// The command to dispatch on release or accessibility press.
        let perform: @MainActor () -> Void

        /// Supplies the command's complete presentation and activation.
        package init(title: String, image: NSImage?, fill: NSColor, ink: NSColor, perform: @escaping @MainActor () -> Void) {
            self.title = title
            self.image = image
            self.fill = fill
            self.ink = ink
            self.perform = perform
        }
    }

    /// The actual controls, in visual left-to-right order.
    package private(set) var buttons: [NSButton] = []
    /// Commands in the same order as the native buttons.
    private let actions: [Action]
    /// Each label leaves this much breathing room on either end.
    private static let titleInset: CGFloat = 10
    /// A word-only or short translated command remains comfortably targetable.
    private static let minimumWidth: CGFloat = 48

    /// Mounts one contiguous native button per action.
    package init(actions: [Action]) {
        self.actions = actions
        super.init(frame: .zero)
        clipsToBounds = true
        setAccessibilityElement(false)
        buttons = actions.enumerated().map { index, action in
            let button = NSButton(title: action.title, target: self, action: #selector(pressed(_:)))
            button.tag = index
            button.isBordered = false
            button.lineBreakMode = .byTruncatingTail
            button.imagePosition = .imageLeading
            button.image = action.image
            button.contentTintColor = action.ink
            button.attributedTitle = NSAttributedString(string: action.title, attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold), .foregroundColor: action.ink])
            button.setAccessibilityLabel(action.title)
            button.wantsLayer = true
            button.layer?.backgroundColor = action.fill.cgColor
            addSubview(button)
            return button
        }
    }

    /// A swipe action group always has a supplied set of commands.
    package required init?(coder: NSCoder) { nil }

    /// Natural strip width, with room for every translated title and its glyph.
    package var measuredWidth: CGFloat {
        buttonWidths.reduce(0, +)
    }

    /// The native button under a visible point, using its full painted bounds.
    package func button(at point: CGPoint) -> NSButton? {
        buttons.first { $0.frame.contains(point) }
    }

    /// Lays each button flush against the next for the row's full height.
    package override func layout() {
        super.layout()
        let natural = buttonWidths
        let total = natural.reduce(0, +)
        guard total > 0 else { return }
        var x = bounds.minX
        for (button, width) in zip(buttons, natural) {
            let next = x + width * bounds.width / total
            button.frame = CGRect(x: x, y: bounds.minY, width: next - x, height: bounds.height)
            x = next
        }
    }

    /// Measures each command independently so short labels only take their own width.
    private var buttonWidths: [CGFloat] {
        buttons.map { max(Self.minimumWidth, ceil($0.intrinsicContentSize.width) + Self.titleInset * 2) }
    }

    /// Dispatches both native clicks and accessibility presses through the same command.
    @objc private func pressed(_ button: NSButton) {
        guard actions.indices.contains(button.tag), button.isEnabled else { return }
        actions[button.tag].perform()
    }
}
