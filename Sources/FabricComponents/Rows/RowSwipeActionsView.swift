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

    /// Frames in writing order while the action surface moves in and the conversation gives it space.
    nonisolated package struct Reveal {
        /// The action surface, which extends beyond the clipped row until fully open.
        package let actions: CGRect
        /// The portion of the row still available to its existing content.
        private let content: CGRect
        /// Translation of the conversation away from the action edge.
        private let shift: CGFloat

        /// A leading-edge action pushes the content along. A trailing reveal stops the slide before the identity clips.
        package init(in bounds: CGRect, leading: Bool, width: CGFloat, distance: CGFloat, travel: CGFloat, gap: CGFloat) {
            let reveal = min(distance, width)
            let actionStart = leading ? bounds.minX + reveal - width : bounds.maxX - reveal
            actions = CGRect(x: actionStart, y: bounds.minY, width: width, height: bounds.height)
            let remaining = max(bounds.width - reveal - (leading ? 0 : gap), 0)
            content = CGRect(x: bounds.minX + (leading ? reveal : 0), y: bounds.minY, width: remaining, height: bounds.height)
            shift = leading ? reveal : -min(reveal, travel)
        }

        /// Text loses width at its tail. A mark or picture keeps its full shape or moves out of view.
        package func frame(for frame: CGRect, truncates: Bool) -> CGRect {
            let translated = frame.offsetBy(dx: shift, dy: 0)
            let available = max(content.maxX - translated.minX, 0)
            let width = truncates ? min(translated.width, available) : (translated.width <= available ? translated.width : 0)
            return CGRect(x: translated.minX, y: translated.minY, width: width, height: translated.height)
        }
    }

    /// The actual controls, in visual left-to-right order.
    package private(set) var buttons: [NSButton] = []
    /// Commands in the same order as the native buttons.
    private let actions: [Action]
    /// Each label leaves this much breathing room on either end.
    private static let titleInset: CGFloat = 10
    /// A word-only or short translated command remains comfortably targetable.
    private static let minimumButtonWidth: CGFloat = 48
    /// Exposes the first part of the conversation name, including room for its ellipsis.
    private static let readableTitleWidth: CGFloat = 64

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

    /// Keeps space for the leading parts and a readable title while protecting the commands' minimum hit widths.
    package func width(in row: CGFloat, titleInset: CGFloat) -> CGFloat {
        let minimum = Self.minimumButtonWidth * CGFloat(buttons.count)
        return min(measuredWidth, max(row - titleInset - Self.readableTitleWidth, min(minimum, row)))
    }

    /// The native button under a visible point, using its full painted bounds.
    package func button(at point: CGPoint) -> NSButton? {
        buttons.first { $0.frame.contains(point) }
    }

    /// Lays each button flush against the next for the row's full height.
    package override func layout() {
        super.layout()
        let natural = buttonWidths
        guard !natural.isEmpty else { return }
        let floor = min(Self.minimumButtonWidth, bounds.width / CGFloat(natural.count))
        let extra = max(bounds.width - floor * CGFloat(natural.count), 0)
        let flexible = max(natural.reduce(0, +) - floor * CGFloat(natural.count), 1)
        var x = bounds.minX
        for (button, width) in zip(buttons, natural) {
            let next = x + floor + (width - floor) * extra / flexible
            button.frame = CGRect(x: x, y: bounds.minY, width: next - x, height: bounds.height)
            x = next
        }
    }

    /// Measures each command independently so short labels only take their own width.
    private var buttonWidths: [CGFloat] {
        buttons.map { max(Self.minimumButtonWidth, ceil($0.intrinsicContentSize.width) + Self.titleInset * 2) }
    }

    /// Dispatches both native clicks and accessibility presses through the same command.
    @objc private func pressed(_ button: NSButton) {
        guard actions.indices.contains(button.tag), button.isEnabled else { return }
        actions[button.tag].perform()
    }
}
