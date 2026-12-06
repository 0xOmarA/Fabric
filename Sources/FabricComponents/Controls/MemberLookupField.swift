public import AppKit

/// The Find members search field in DESIGN §3.13.5 and channel-header/041.
nonisolated package enum MemberLookupFieldMetrics {
    /// Gap below the sheet tabs.
    package static let top: CGFloat = 14.75
    /// Slack's Find people field's height.
    package static let height: CGFloat = 38
    /// How far the field reaches past its host's side inset, as Slack's.
    package static let outset: CGFloat = 1
    /// Gap between the field and the table.
    package static let gap: CGFloat = 8
    /// The measured plate radius.
    package static let radius = TextFieldChromeVariant.radius
    /// The initial text measure before the sheet sets its actual width.
    package static let initialWidth: CGFloat = 520
    /// The magnifier's optical start.
    package static let glyphInset: CGFloat = 11.5
    /// The native text rect starts one label inset before the drawn text's edge.
    package static let editorInset: CGFloat = 35
    /// Optically centres the type in the plate.
    package static let textDrop: CGFloat = 1.5
    /// The cancel icon and its trailing clearance.
    package static let cancelSide: CGFloat = 16
    /// The space after the cancel target.
    package static let cancelTrailing: CGFloat = 10
    /// Between the editor and its native cancel button.
    package static let editClearance: CGFloat = 4
    /// The outline stays fully inside the field.
    package static let stroke: CGFloat = 1
    /// The placeholder's share of the field foreground.
    package static let placeholderAlpha: CGFloat = 0.85

    /// The rectangle the resting text and the placeholder are drawn in.
    package static func editorFrame(in frame: CGRect, lineHeight: CGFloat, cancel: CGRect) -> CGRect {
        let trailing = cancel.isEmpty ? frame.maxX - cancelTrailing : cancel.minX - editClearance
        return CGRect(x: frame.minX + editorInset, y: frame.minY + ((frame.height - lineHeight) / 2).rounded() + textDrop,
                      width: max(trailing - frame.minX - editorInset, 0), height: lineHeight)
    }

    /// Leaves the native cancel button in the same spot for mouse and keyboard.
    package static func cancelFrame(in frame: CGRect) -> CGRect {
        CGRect(x: frame.maxX - cancelTrailing - cancelSide, y: frame.minY + ((frame.height - cancelSide) / 2).rounded(),
               width: cancelSide, height: cancelSide)
    }
}

/// A native search field whose outline, glyph and focus ring have one measured geometry.
open class MemberLookupField: NSSearchField {
    /// The current palette, with the glyph tinted when drawn.
    package struct Palette {
        /// Text and magnifier.
        package let ink: NSColor
        /// The field background.
        package let fill: NSColor
        /// The outline's colour.
        package let edge: NSColor
        /// The text role with the placeholder's opacity.
        package let placeholder: NSColor
        /// The edge and halo while the field has the keyboard, Slack's focus look; none keeps the system ring.
        package let focus: NSColor?
        /// The insertion point, the text's colour when none.
        package let caret: NSColor?
        /// The magnifier, the text's colour when none.
        package let glyph: NSColor?

        /// Resolves the native search field's semantic colours.
        package init(ink: NSColor, fill: NSColor, edge: NSColor, placeholder: NSColor, focus: NSColor? = nil, caret: NSColor? = nil, glyph: NSColor? = nil) {
            self.ink = ink
            self.fill = fill
            self.edge = edge
            self.placeholder = placeholder
            self.focus = focus
            self.caret = caret
            self.glyph = glyph
        }
    }

    /// Maps the field's current effective appearance to its measured roles.
    private let palette: (NSAppearance) -> Palette
    /// Builds the native magnifier in the active foreground colour.
    private let magnifier: (NSColor) -> NSImage?
    /// The words drawn through the native search cell.
    private var placeholder = ""
    /// Slack's halo outside the field while it has the keyboard.
    private let halo = ComponentFocusHaloLayer()
    /// Whether the field has the keyboard, which draws Slack's focus look when the palette has one.
    package private(set) var keyboardFocused = false

    /// Installs the native field with its standard search editing flags and the lookup's own cell
    /// (`MemberLookupCell`) unless `editorCell` replaces it.
    package init(
        editorFont: NSFont, editorCell: NSSearchFieldCell? = nil, palette: @escaping (NSAppearance) -> Palette, magnifier: @escaping (NSColor) -> NSImage?
    ) {
        self.palette = palette
        self.magnifier = magnifier
        let metrics = MemberLookupFieldMetrics.self
        super.init(frame: CGRect(x: 0, y: 0, width: metrics.initialWidth, height: metrics.height))
        let lookupCell = editorCell ?? MemberLookupCell(textCell: "")
        cell = lookupCell
        (lookupCell as? AccessibleSearchCell)?.editedField = self
        isBezeled = false
        isBordered = false
        drawsBackground = false
        isEditable = true
        isSelectable = true
        focusRingType = .exterior
        font = editorFont
        usesSingleLineMode = true
        cell?.wraps = false
        cell?.isScrollable = true
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.addSublayer(halo)
        applyColours()
    }

    /// The field is supplied a palette in code.
    public required init?(coder: NSCoder) { nil }

    /// An attributed placeholder draws without changing the search cell's native text editor.
    override public var placeholderString: String? {
        get { placeholder }
        set {
            placeholder = newValue ?? ""
            applyColours()
        }
    }

    /// Refreshes colours when the field's host appearance changes.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// Resolves the current text palette independently from the field's edit state.
    package func applyColours() {
        let colours = palette(effectiveAppearance)
        textColor = colours.ink
        var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: colours.placeholder]
        if let font {
            attributes[.font] = font
        }
        placeholderAttributedString = NSAttributedString(string: placeholder, attributes: attributes)
        // A new text colour resets the field editor's typing attributes: its tight line is given back.
        if let editor = currentEditor() {
            SetupEditorLine.tighten(editor, font: font)
        }
        focusRingType = colours.focus == nil ? .exterior : .none
        (currentEditor() as? NSTextView)?.insertionPointColor = colours.caret ?? colours.ink
        placeHalo()
        needsDisplay = true
    }

    /// Takes the keyboard and draws the focus look.
    override open func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        setKeyboardFocused(true)
        return true
    }

    /// Keeps the focus look while the field editor still has the keyboard once editing ends.
    override open func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        setKeyboardFocused(currentEditor() != nil)
    }

    /// Redraws the edge, the halo and the caret for the keyboard coming or going.
    private func setKeyboardFocused(_ focused: Bool) {
        keyboardFocused = focused
        applyColours()
    }

    /// Shows the halo just outside the field while it has the keyboard.
    private func placeHalo() {
        let focus = keyboardFocused ? palette(effectiveAppearance).focus : nil
        halo.placeHalo(around: bounds, radius: MemberLookupFieldMetrics.radius, link: focus?.cgColor, shown: focus != nil)
    }

    /// Keeps the halo round the field as it resizes.
    override open func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeHalo()
    }

    /// Draws one face and its glyph behind the native cell.
    override public func draw(_ dirtyRect: NSRect) {
        let metrics = MemberLookupFieldMetrics.self
        let colours = palette(effectiveAppearance)
        let half = metrics.stroke / 2
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: half, dy: half), xRadius: metrics.radius, yRadius: metrics.radius)
        colours.fill.setFill()
        shape.fill()
        (keyboardFocused ? colours.focus ?? colours.edge : colours.edge).setStroke()
        shape.lineWidth = metrics.stroke
        shape.stroke()
        if let glyph = magnifier(colours.glyph ?? colours.ink) {
            let size = glyph.size
            let rect = CGRect(x: metrics.glyphInset, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height)
            glyph.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        super.draw(dirtyRect)
    }

    /// Native keyboard focus follows the corners of the visible field.
    override public func drawFocusRingMask() {
        let radius = MemberLookupFieldMetrics.radius
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }

    /// The input focus targets its full visible bounds.
    override public var focusRingMaskBounds: NSRect { bounds }
}

/// The lookup's cell (DESIGN §3.13.5): the text after the magnifier, one line high and centred on the field, the field
/// editor of a click or of the keyboard moving in exactly where the placeholder is drawn, no search button, and the
/// cancel button 16 pt, 10 pt from the trailing edge. Without it AppKit drew the text and the insertion point at the top
/// of the 36 pt field (`CenteredTextTests`).
open class MemberLookupCell: AccessibleSearchCell {
    /// The text between the glyph and the cancel button.
    override open func searchTextRect(forBounds rect: NSRect) -> NSRect {
        let font = font ?? .systemFont(ofSize: NSFont.systemFontSize)
        let line = (font.ascender - font.descender + font.leading).rounded(.up)
        return MemberLookupFieldMetrics.editorFrame(in: rect, lineHeight: line, cancel: cancelButtonRect(forBounds: rect))
    }

    /// The field editor's frame: across as the text, and down so the line it types on, and its insertion point, sit in
    /// the field's middle as the resting text does (`SetupEditorLine.centre(of:secure:)`); the field editor lays its
    /// line out about 1.5 pt lower than the cell draws the resting text in the same frame.
    open func editingRect(forBounds rect: NSRect) -> NSRect {
        let font = font ?? .systemFont(ofSize: NSFont.systemFontSize)
        let text = searchTextRect(forBounds: rect)
        let top = SetupEditorLine.top(of: font, secure: false, middle: rect.midY, tight: true)
        return NSRect(x: text.minX, y: top, width: text.width, height: SetupEditorLine.tightHeight(of: font))
    }

    /// The field editor that keeps the tight line (`TightFieldEditor`), kept with the cell.
    private var tightEditor: TightFieldEditor?

    /// A field editor that keeps the tight line.
    override open func fieldEditor(for controlView: NSView) -> NSTextView? {
        guard let font else {
            return super.fieldEditor(for: controlView)
        }
        let editor = tightEditor ?? TightFieldEditor.make(for: font)
        editor.tightStyle = SetupEditorLine.tightStyle(of: font)
        tightEditor = editor
        return editor
    }

    /// The placeholder held aside while the field editor is up (`SetupPlaceholderHold`): AppKit's search cell draws its
    /// own 2 pt above the editor's line while the field has the keyboard and holds nothing.
    private var hold = SetupPlaceholderHold()

    /// The placeholder; one set while the field is edited is held until editing ends.
    override open var placeholderAttributedString: NSAttributedString? {
        get { super.placeholderAttributedString }
        set {
            if !hold.take(newValue) {
                super.placeholderAttributedString = newValue
            }
        }
    }

    /// The placeholder assistive applications read, held or not.
    override open func accessibilityPlaceholderValue() -> String? {
        hold.held?.string ?? super.accessibilityPlaceholderValue()
    }

    /// The editor of a click sits on the resting text's line; the placeholder is held aside first.
    override open func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        holdPlaceholder()
        super.edit(withFrame: editingRect(forBounds: controlView.bounds), in: controlView, editor: textObj, delegate: delegate, event: event)
        SetupEditorLine.tighten(textObj, font: font)
    }

    /// The editor of focus moved into the field sits on the resting text's line; the placeholder is held aside first.
    override open func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        holdPlaceholder()
        super.select(
            withFrame: editingRect(forBounds: controlView.bounds), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
        SetupEditorLine.tighten(textObj, font: font)
    }

    /// Takes the placeholder from AppKit and holds it, once per editing.
    private func holdPlaceholder() {
        guard !hold.editing else { return }
        let placeholder = SetupPlaceholderHold.release(from: self)
        // An unspecified search placeholder defaults to “Search” in AppKit. The centered line draws its own.
        super.placeholderString = ""
        hold.begin(holding: placeholder)
    }

    /// The field editor goes: the held placeholder is the cell's again.
    override open func endEditing(_ textObj: NSText) {
        SetupEditorLine.tighten(textObj, font: nil)
        super.endEditing(textObj)
        if hold.editing {
            let placeholder = hold.end()
            super.placeholderAttributedString = placeholder
        }
    }

    /// The glyph, the cancel button and the text as AppKit draws them, then, while the field is edited and holds nothing,
    /// the held placeholder on the field editor's line.
    override open func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        super.drawInterior(withFrame: cellFrame, in: controlView)
        guard let held = hold.held, let editor = (controlView as? NSControl)?.currentEditor(), editor.string.isEmpty else {
            return
        }
        SetupEditorLine.draw((held, 0), in: editingRect(forBounds: cellFrame), cell: self, tight: font)
    }

    /// No search button: the field draws the glyph.
    override open func searchButtonRect(forBounds rect: NSRect) -> NSRect {
        .zero
    }

    /// The cancel button, 16 pt, 10 pt from the trailing edge.
    override open func cancelButtonRect(forBounds rect: NSRect) -> NSRect {
        MemberLookupFieldMetrics.cancelFrame(in: rect)
    }
}
