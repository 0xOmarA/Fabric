package import AppKit

/// A bounded list of native choice fields under the poll editor's fixed header (DESIGN C44 and C55).
package final class ComposerPollChoiceList: NSScrollView {
    /// The poll header stays above the list as it scrolls.
    nonisolated package static let headerHeight: CGFloat = 36
    /// A choice keeps its full height even when only a few fit.
    nonisolated package static let fieldHeight: CGFloat = 32
    /// The rounded corners of each poll choice.
    nonisolated package static let fieldRadius: CGFloat = 6
    /// The separation between choices.
    nonisolated package static let fieldGap: CGFloat = 6
    /// Opens with three choices and room for one more, so adding it does not move the active row.
    nonisolated package static let visibleSlots = 4
    /// Choices from this index onward can show Remove.
    nonisolated package static let firstRemovableChoice = 2
    /// Space after the choice viewport, including the separator under the poll.
    nonisolated package static let footerHeight: CGFloat = fieldGap + ComposerFieldMetrics.edge
    /// The measured Remove and Cancel targets.
    private static let toolSide = ComposerReplyMetrics.closeSide
    /// The choice text keeps the component’s measured inset.
    fileprivate static let choiceTextInset: CGFloat = 8
    /// The clear space between a choice and its Remove button.
    private static let removeGap: CGFloat = 4

    /// The flipped document keeps choices in their spoken order.
    package let choices = ChoiceDocument()

    /// A transparent vertical viewport for native editing controls.
    package init() {
        super.init(frame: .zero)
        borderType = .noBorder
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        scrollerStyle = .overlay
        documentView = choices
        identifier = NSUserInterfaceItemIdentifier("fabric.part.poll-choices")
    }

    /// Choice lists are assembled in code.
    package required init?(coder: NSCoder) { nil }

    /// The measured height of all the choices and the gaps between them.
    nonisolated package static func contentHeight(fields: Int) -> CGFloat {
        CGFloat(fields) * fieldHeight + CGFloat(max(fields - 1, 0)) * fieldGap
    }

    /// Reserves the same viewport as answers are added, within the available card height.
    /// Ends at a complete choice when space permits, so a resting viewport does not slice the next Remove button.
    nonisolated package static func viewportHeight(target: CGFloat, available: CGFloat, fields: Int = visibleSlots) -> CGFloat {
        let least = contentHeight(fields: min(max(fields, 1), 2))
        let cap = min(contentHeight(fields: visibleSlots), max(target, least), max(available, 0)).rounded(.down)
        let complete = Int((cap + fieldGap) / (fieldHeight + fieldGap))
        return complete == 0 ? cap : contentHeight(fields: complete)
    }

    /// Fixes the viewport beneath the header while keeping every choice in the scrollable document.
    package func place(width: CGFloat, bandHeight: CGFloat, fields: Int) {
        let readingPosition = contentView.bounds.origin
        frame = CGRect(x: 0, y: Self.headerHeight, width: width, height: max(bandHeight - Self.headerHeight - Self.footerHeight, 0))
        choices.frame = CGRect(x: 0, y: 0, width: width, height: Self.contentHeight(fields: fields))
        var viewport = contentView.bounds
        viewport.origin = readingPosition
        let origin = contentView.constrainBoundsRect(viewport).origin
        if origin != contentView.bounds.origin {
            contentView.scroll(to: origin)
            reflectScrolledClipView(contentView)
        }
    }

    /// Mounts the real controls in their scroll document without changing any field editor.
    package func placeChoices(fields: [NSView], removeButtons: [NSView], direction: NSUserInterfaceLayoutDirection) {
        let inset = ComposerFieldMetrics.textInset
        let width = max(choices.bounds.width - 2 * inset, 0)
        let side = Self.toolSide
        var y: CGFloat = 0
        for (index, pair) in zip(fields, removeButtons).enumerated() where !pair.0.isHidden {
            let (field, remove) = pair
            let occupied = index >= Self.firstRemovableChoice ? side + Self.removeGap : 0
            let fieldWidth = max(width - occupied, 0)
            let height = (field as? ComposerPollChoiceField)?.height(forWidth: fieldWidth) ?? Self.fieldHeight
            let line = CGRect(x: inset, y: y, width: fieldWidth, height: height)
            let removeFrame = CGRect(x: inset + width - side, y: y + (height - side) / 2, width: side, height: side)
            field.frame = Self.fromLeading(line, width: choices.bounds.width, direction: direction)
            remove.frame = Self.fromLeading(removeFrame, width: choices.bounds.width, direction: direction)
            y += height + Self.fieldGap
        }
        choices.frame.size.height = max(0, y - Self.fieldGap)
    }

    /// Mirrors a choice or header action from the leading edge.
    fileprivate static func fromLeading(_ frame: CGRect, width: CGFloat, direction: NSUserInterfaceLayoutDirection) -> CGRect {
        if direction == .rightToLeft {
            return CGRect(x: width - frame.maxX, y: frame.minY, width: frame.width, height: frame.height)
        }
        return frame
    }

    /// The native field document reads from top to bottom.
    package final class ChoiceDocument: NSView {
        /// Positions the first choice next to the header.
        override package var isFlipped: Bool { true }
    }
}

/// The fixed poll header keeps the option menu and Cancel visible while the choices scroll.
package enum ComposerPollHeader {
    /// The title and option share the standard tool-row spacing.
    private static let menuGap: CGFloat = 8
    /// The small Cancel icon within its native target.
    package static let glyphSize: CGFloat = 12
    /// A native pull-down preserves AppKit's menu navigation and first choice.
    package static func options(font: NSFont, spoken: String) -> NSPopUpButton {
        let menu = NSPopUpButton(frame: .zero, pullsDown: true)
        menu.isBordered = false
        menu.font = font
        menu.setAccessibilityLabel(spoken)
        menu.cell?.setAccessibilityLabel(spoken)
        return menu
    }

    /// Keeps the trailing Cancel target fixed for either writing direction.
    package static func place(width: CGFloat, title: NSTextField, options: NSPopUpButton, close: NSView, direction: NSUserInterfaceLayoutDirection) {
        let middle = ComposerPollChoiceList.headerHeight / 2
        let inset = ComposerFieldMetrics.textInset
        let tool = ComposerReplyMetrics.closeSide
        title.sizeToFit()
        options.sizeToFit()
        let name = CGRect(x: inset, y: middle - title.frame.height / 2, width: title.frame.width, height: title.frame.height)
        let menu = CGRect(x: name.maxX + menuGap, y: middle - options.frame.height / 2, width: options.frame.width, height: options.frame.height)
        let cancel = CGRect(x: width - inset - tool, y: middle - tool / 2, width: tool, height: tool)
        for (view, rect) in [(title as NSView, name), (options, menu), (close, cancel)] {
            view.frame = ComposerPollChoiceList.fromLeading(rect, width: width, direction: direction)
        }
    }
}

/// The poll's 32 pt native field uses an inside focus outline and keeps AppKit's editor.
package final class ComposerPollChoiceField: NSTextField {
    /// The ink in the full field behind the native line.
    private let fill: NSColor
    /// The theme's C69 focus ink.
    private let focusInk: NSColor
    /// The native field editor is editing this choice.
    package var showsFocus = false {
        didSet { refreshOutline() }
    }

    /// The variant keeps the same editing and accessibility behaviour as a native text field.
    package init(fill: NSColor, focusInk: NSColor) {
        self.fill = fill
        self.focusInk = focusInk
        super.init(frame: .zero)
        cell = ComposerPollChoiceCell(textCell: "")
        isEditable = true
        isSelectable = true
        isBordered = false
        drawsBackground = false
        usesSingleLineMode = false
        lineBreakMode = .byWordWrapping
        cell?.wraps = true
        cell?.isScrollable = false
        focusRingType = .none
        wantsLayer = true
        layer?.cornerRadius = ComposerPollChoiceList.fieldRadius
        refreshOutline()
    }

    /// The choice list creates fields in code.
    package required init?(coder: NSCoder) { nil }

    /// Gives a long answer vertical room within the independently scrollable list.
    package func height(forWidth width: CGFloat) -> CGFloat {
        guard let font, width > 2 * ComposerPollChoiceList.choiceTextInset, !stringValue.isEmpty else {
            return ComposerPollChoiceList.fieldHeight
        }
        let available = width - 2 * ComposerPollChoiceList.choiceTextInset
        let measured = (stringValue as NSString).boundingRect(
            with: CGSize(width: available, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).height
        return max(ComposerPollChoiceList.fieldHeight, measured.rounded(.up) + 12)
    }

    /// The choice and its Remove button share this measured text centre.
    package var lineFrame: CGRect {
        (cell as? ComposerPollChoiceCell)?.lineFrame(in: bounds) ?? bounds
    }

    /// Resolves the focus colour without changing the native text drawing path.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshOutline()
    }

    /// Disabled choices drop the focus outline immediately.
    override package var isEnabled: Bool {
        didSet { refreshOutline() }
    }

    /// Only the active, enabled field gets an outline.
    private func refreshOutline() {
        let state = InteractionState(isEnabled: isEnabled, isFocused: showsFocus)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fill.cgColor
            layer?.borderColor = state.drawsFocus ? focusInk.cgColor : nil
            layer?.borderWidth = state.drawsFocus ? ComposerFieldMetrics.edge : 0
        }
    }
}

/// The native choice editor, placeholder and text use the same one-line rectangle.
private final class ComposerPollChoiceCell: NSTextFieldCell {
    /// Centres and insets the font’s full line in every editing state.
    func lineFrame(in bounds: CGRect) -> CGRect {
        guard let font else { return bounds }
        let lineHeight = (font.ascender - font.descender + font.leading).rounded(.up)
        let height = min(bounds.height, bounds.height <= ComposerPollChoiceList.fieldHeight ? lineHeight : bounds.height - 12)
        let inset = min(ComposerPollChoiceList.choiceTextInset, bounds.width / 2)
        return CGRect(x: bounds.minX + inset, y: bounds.midY - height / 2, width: bounds.width - 2 * inset, height: height)
    }

    /// Draws the entered answer or its native placeholder on the shared line.
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.drawInterior(withFrame: lineFrame(in: controlView.bounds), in: controlView)
    }

    /// A pointer click uses the same line for the field editor.
    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: lineFrame(in: controlView.bounds), in: controlView, editor: textObj, delegate: delegate, event: event)
    }

    /// Tab and programmatic focus select text in the same editor rectangle.
    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: lineFrame(in: controlView.bounds), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
    }
}
