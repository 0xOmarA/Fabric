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
    /// Natural button widths and the tighter widths that can still draw the complete commands.
    private var buttonWidths: [(natural: CGFloat, text: CGFloat)] = []
    /// Each label leaves this much breathing room on either end.
    private static let titleInset: CGFloat = 10
    /// A word-only or short translated command remains comfortably targetable.
    private static let minimumButtonWidth: CGFloat = 48
    /// A narrow strip can relax the padding and icon before it has to shorten a command.
    private static let compactButtonWidth: CGFloat = 36
    /// Exposes the first part of the conversation name, including room for its ellipsis.
    private static let readableTitleWidth: CGFloat = 64
    /// Protects a shorter prefix when several localized commands need more of the row.
    private static let minimumTitleWidth: CGFloat = 42
    /// Room for the native button cell to draw both sides of a tight text-only label.
    private static let compactLabelPadding: CGFloat = 8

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
        buttonWidths = buttons.map { button in
            let text = max(Self.compactButtonWidth, ceil(button.attributedTitle.size().width) + Self.compactLabelPadding)
            let natural = max(Self.minimumButtonWidth, ceil(button.intrinsicContentSize.width) + Self.titleInset * 2, text)
            return (natural, text)
        }
    }

    /// A swipe action group always has a supplied set of commands.
    package required init?(coder: NSCoder) { nil }

    /// Natural strip width, with room for every translated title and its glyph.
    package var measuredWidth: CGFloat {
        buttonWidths.map(\.natural).reduce(0, +)
    }

    /// Leaves room for the leading parts and title, while preserving room for the commands' words where possible.
    package func width(in row: CGFloat, titleInset: CGFloat) -> CGFloat {
        let available = max(row - titleInset, 0)
        let textOnly = min(compactWidth, max(available - Self.minimumTitleWidth, 0))
        return min(measuredWidth, max(textOnly, available - Self.readableTitleWidth))
    }

    /// The native button under a visible point, using its full painted bounds.
    package func button(at point: CGPoint) -> NSButton? {
        buttons.first { $0.frame.contains(point) }
    }

    /// Lays each button flush against the next for the row's full height.
    package override func layout() {
        super.layout()
        let compact = compactWidth
        guard compact > 0 else { return }
        let textScale = min(bounds.width / compact, 1)
        let paddingScale = max(bounds.width - compact, 0) / max(measuredWidth - compact, 1)
        var x = bounds.minX
        for (index, (button, widths)) in zip(buttons, buttonWidths).enumerated() {
            let measured = widths.text * textScale + (widths.natural - widths.text) * paddingScale
            let next = index == buttons.count - 1 ? bounds.maxX : x + measured
            let width = next - x
            let symbol = actions[button.tag].image
            let image = width >= widths.text + (symbol?.size.width ?? 0) + 4 ? symbol : nil
            if button.image !== image { button.image = image }
            button.frame = CGRect(x: x, y: bounds.minY, width: width, height: bounds.height)
            x = next
        }
    }

    /// The sum of the widths needed for the complete text even when the original padding and icons do not fit.
    private var compactWidth: CGFloat {
        buttonWidths.map(\.text).reduce(0, +)
    }

    /// Dispatches both native clicks and accessibility presses through the same command.
    @objc private func pressed(_ button: NSButton) {
        guard actions.indices.contains(button.tag), button.isEnabled else { return }
        actions[button.tag].perform()
    }
}
