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
    /// Space after the choice viewport, including the separator under the poll.
    nonisolated package static let footerHeight: CGFloat = fieldGap + ComposerFieldMetrics.edge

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

    /// Preserves one full choice when possible and keeps the whole composer inside the card.
    nonisolated package static func viewportHeight(fields: Int, target: CGFloat, available: CGFloat) -> CGFloat {
        min(contentHeight(fields: fields), max(target, fieldHeight), max(available, 0))
    }

    /// Fixes the viewport beneath the header while keeping every choice in the scrollable document.
    package func place(width: CGFloat, bandHeight: CGFloat, fields: Int) {
        frame = CGRect(x: 0, y: Self.headerHeight, width: width, height: max(bandHeight - Self.headerHeight - Self.footerHeight, 0))
        choices.frame = CGRect(x: 0, y: 0, width: width, height: Self.contentHeight(fields: fields))
    }

    /// The native field document reads from top to bottom.
    package final class ChoiceDocument: NSView {
        /// Positions the first choice next to the header.
        override package var isFlipped: Bool { true }
    }
}

/// The poll's 32 pt native field uses an inside focus outline and keeps AppKit's editor.
package final class ComposerPollChoiceField: NSTextField {
    /// The theme's C69 focus ink.
    private let focusInk: NSColor
    /// The native field editor is editing this choice.
    package var showsFocus = false {
        didSet { refreshOutline() }
    }

    /// The variant keeps the same editing and accessibility behaviour as a native text field.
    package init(fill: NSColor, focusInk: NSColor) {
        self.focusInk = focusInk
        super.init(frame: .zero)
        cell = ComposerPollChoiceCell(textCell: "")
        isEditable = true
        isSelectable = true
        isBordered = false
        drawsBackground = true
        backgroundColor = fill
        focusRingType = .none
        wantsLayer = true
        layer?.cornerRadius = ComposerPollChoiceList.fieldRadius
        refreshOutline()
    }

    /// The choice list creates fields in code.
    package required init?(coder: NSCoder) { nil }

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
            layer?.borderColor = state.drawsFocus ? focusInk.cgColor : nil
            layer?.borderWidth = state.drawsFocus ? ComposerFieldMetrics.edge : 0
        }
    }
}

/// The native choice editor, placeholder and text use the same one-line rectangle.
private final class ComposerPollChoiceCell: NSTextFieldCell {
    /// Centres the font's full line inside the field without moving its leading edge.
    func lineFrame(in bounds: CGRect) -> CGRect {
        guard let font else { return bounds }
        let height = min((font.ascender - font.descender + font.leading).rounded(.up), bounds.height)
        return CGRect(x: bounds.minX, y: bounds.midY - height / 2, width: bounds.width, height: height)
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
