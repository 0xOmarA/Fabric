package import AppKit

/// The geometry of Slack's sidebar find field, measured on the reference Slack (`c-filter_input--themed
/// c-filter_input--small` under its sidebar header, 2026-12-05).
nonisolated package enum SidebarFindFieldMetrics {
    /// The box: Slack's 28 pt field.
    package static let height: CGFloat = 28
    /// The box's corners.
    package static let radius: CGFloat = 8
    /// The box's 1 pt edge at rest.
    package static let edge: CGFloat = 1
    /// The keyboard ring's line outside the box (Slack's `0 0 0 1px` shadow).
    package static let ring: CGFloat = 1
    /// How far the halo reaches outside the box, the ring's line included (Slack's `0 0 0 5px` shadow). The view reaches
    /// this far past the box on every side to draw it.
    package static let outset: CGFloat = 5
    /// The box's inset from each side of the pane, the same as the rows' pills.
    package static let sideInset: CGFloat = 8
    /// The gap between the box and the list.
    package static let below: CGFloat = 4
    /// The gap Home's header keeps above the box, Slack's filter row padding.
    package static let homeAbove: CGFloat = 8
    /// The room Home's list keeps above its first row (Slack's 6 pt before its first sidebar item).
    package static let listLead: CGFloat = 6
    /// The room the DMs page's list keeps above its first row, Slack's top anchor.
    package static let directMessagesLead: CGFloat = 1
    /// The find glyph's square.
    package static let glyphSide: CGFloat = 16
    /// The clear button's square.
    package static let clearSide: CGFloat = 18
    /// The clear glyph's size, which draws the bold symbol's circle 16 pt across as Slack's.
    package static let clearGlyph: CGFloat = 15.5
    /// The clear button's distance from the box's trailing edge.
    package static let clearTrailing: CGFloat = 5
    /// The gap between the text and the clear button.
    package static let clearGap: CGFloat = 4

    /// The band the field takes under the list header: the box, the gap under it, and in Home the list's own lead.
    package static func band(_ variant: SidebarFindField.Variant) -> CGFloat {
        above(variant) + height + below + (variant == .conversations ? listLead : directMessagesLead)
    }

    /// The gap between the header and the box.
    package static func above(_ variant: SidebarFindField.Variant) -> CGFloat {
        variant == .conversations ? homeAbove : 0
    }

    /// The visible box inside a view that reaches `outset` past it on every side.
    package static func box(in bounds: CGRect) -> CGRect {
        bounds.insetBy(dx: outset, dy: outset)
    }

    /// The view's frame for a box whose top edge is `top`, from `minX` to `maxX` of the pane, in a superview whose y
    /// grows upward.
    package static func frame(top: CGFloat, minX: CGFloat, maxX: CGFloat) -> CGRect {
        let box = CGRect(x: minX + sideInset, y: top - height, width: max(maxX - minX - 2 * sideInset, 0), height: height)
        return box.insetBy(dx: -outset, dy: -outset)
    }
}

/// Slack's find field at the top of the sidebar ("Find a conversation…" in Home, "Find a DM…" in the DMs view): a
/// 28 pt box with 8 pt corners, a translucent fill and a 1 pt edge; the 16 pt find glyph, then the 13 pt text; with
/// text, the clear button, a filled circle with its cross cut out, 18 pt square 5 pt from the trailing edge. While it
/// has the keyboard the edge goes and Slack's focus look stands outside the box: a 1 pt ring and a halo out to 5 pt.
/// The view reaches `SidebarFindFieldMetrics.outset` past the box on every side to draw them; only the box takes clicks
/// and only the box is reported to assistive applications. In a right-to-left language the glyph, the text and the
/// clear button mirror.
///
/// Typing, the clear button, an Accessibility edit and Escape report the text to `changed`; Escape clears the text
/// and keeps the keyboard, as Slack's does; Down hands the keyboard to `leaveDown`.
package final class SidebarFindField: NSSearchField, NSSearchFieldDelegate {
    /// Home's field or the DMs view's, which Slack lays out apart.
    nonisolated package enum Variant: Sendable, Equatable {
        /// Home's and a space's "Find a conversation…": the glyph 5 pt in, in the text's ink, the text 25 pt in.
        case conversations
        /// The DMs view's "Find a DM…": the glyph 9 pt in, in the placeholder's ink, the text 33 pt in.
        case directMessages

        /// The glyph's distance from the box's leading edge.
        package var glyphInset: CGFloat {
            self == .conversations ? 5 : 9
        }

        /// The text cell's distance from the box's leading edge: AppKit draws and edits the text 2 pt inside it, so the
        /// text stands 25 pt in, as Slack's input with its 4 pt padding does 21 pt in (33 pt in the DMs view).
        package var textInset: CGFloat {
            self == .conversations ? 23 : 31
        }
    }

    /// The field's colours in one appearance.
    package struct Palette {
        /// The typed text, the clear button and Home's glyph.
        package let text: NSColor
        /// The placeholder and the DMs view's glyph.
        package let placeholder: NSColor
        /// The box's fill.
        package let fill: NSColor
        /// The box's 1 pt edge at rest.
        package let edge: NSColor
        /// The keyboard ring's line.
        package let ring: NSColor
        /// The halo outside the ring.
        package let halo: NSColor

        /// A palette from its colours.
        package init(text: NSColor, placeholder: NSColor, fill: NSColor, edge: NSColor, ring: NSColor, halo: NSColor) {
            self.text = text
            self.placeholder = placeholder
            self.fill = fill
            self.edge = edge
            self.ring = ring
            self.halo = halo
        }
    }

    /// The layout and glyph ink of Home's field or the DMs view's.
    package var variant = Variant.conversations {
        didSet {
            guard variant != oldValue else { return }
            applyColours()
        }
    }
    /// The colours in an appearance; the host's palette can change (the DMs view's light pane), so it is read at draw.
    package var palette: @MainActor (NSAppearance) -> Palette {
        didSet { applyColours() }
    }
    /// Told the trimmed or untrimmed text whenever it may have changed.
    package var changed: @MainActor (String) -> Void = { _ in }
    /// Down in the field: true when the host took the keyboard into its list.
    package var leaveDown: @MainActor () -> Bool = { false }
    /// Escape in an empty field gives the keyboard back to the host.
    package var leaveEmpty: @MainActor () -> Void = {}
    /// Return accepts a matching conversation or the empty state's search action.
    package var openMatch: @MainActor () -> Bool = { false }
    /// An open list of direct matches follows Up and Down inside the field.
    package var moveMatch: @MainActor (Int) -> Bool = { _ in false }
    package var leftField: @MainActor () -> Void = {}
    /// The host's conversion of a rect in a view to the screen, nil while the view is in no window: it places the box
    /// assistive applications see.
    package var screenFrame: (@MainActor (NSView, CGRect) -> CGRect?)?
    /// Whether the field has the keyboard, which draws the ring and halo (tests read it back).
    package private(set) var keyboardFocused = false
    /// The untinted find glyph.
    private let findGlyph: NSImage?
    /// The untinted clear glyph.
    private let clearGlyph: NSImage?
    /// The words drawn while the field holds none.
    private var placeholder = ""
    /// A complete shorter prompt where the regular one would lose its last word.
    package var compactPlaceholder: String? {
        didSet { if compactPlaceholder != oldValue { applyColours() } }
    }

    /// A field with its font, untinted glyphs and the clear button's spoken name.
    package init(
        font: NSFont, findGlyph: NSImage?, clearGlyph: NSImage?, clearLabel: String, palette: @escaping @MainActor (NSAppearance) -> Palette
    ) {
        self.findGlyph = findGlyph
        self.clearGlyph = clearGlyph
        self.palette = palette
        let metrics = SidebarFindFieldMetrics.self
        super.init(frame: CGRect(x: 0, y: 0, width: 200, height: metrics.height + 2 * metrics.outset))
        let findCell = SidebarFindCell(textCell: "")
        cell = findCell
        findCell.editedField = self
        isBezeled = false
        isBordered = false
        drawsBackground = false
        isEditable = true
        isSelectable = true
        focusRingType = .none
        self.font = font
        usesSingleLineMode = true
        cell?.wraps = false
        cell?.isScrollable = true
        sendsSearchStringImmediately = true
        sendsWholeSearchString = false
        findCell.cancelButtonCell?.setAccessibilityLabel(clearLabel)
        target = self
        action = #selector(searched(_:))
        delegate = self
        applyColours()
    }

    /// The field is built in code.
    package required init?(coder: NSCoder) { nil }

    /// The placeholder is drawn in the palette's colour.
    override package var placeholderString: String? {
        get { placeholder }
        set {
            placeholder = newValue ?? ""
            applyColours()
        }
    }

    /// The width the placeholder was last fitted to.
    private var fittedWidth: CGFloat = -1

    /// A new width fits the placeholder again.
    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if newSize.width != fittedWidth {
            applyColours()
        }
    }

    /// `text` as Slack draws it in `width`: whole if it fits, else cut at the end with an ellipsis.
    package static func fitted(_ text: String, attributes: [NSAttributedString.Key: Any], in width: CGFloat) -> String {
        func fits(_ words: String) -> Bool { NSAttributedString(string: words, attributes: attributes).size().width <= width }
        guard !fits(text) else { return text }
        var kept = text.hasSuffix("…") ? String(text.dropLast()) : text
        while !kept.isEmpty {
            kept.removeLast()
            let words = kept.trimmingCharacters(in: .whitespaces) + "…"
            if fits(words) { return words }
        }
        return ""
    }

    /// The colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// The direction changed: the glyph, text and clear button take their mirrored places.
    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            alignment = userInterfaceLayoutDirection == .rightToLeft ? .right : .natural
            needsDisplay = true
        }
    }

    /// Resolves the text, placeholder, caret and clear button in the current appearance.
    package func applyColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let colours = palette(effectiveAppearance)
            textColor = colours.text
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: colours.placeholder]
            if let font { attributes[.font] = font }
            if userInterfaceLayoutDirection == .rightToLeft {
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = .right
                attributes[.paragraphStyle] = paragraph
            }
            let room = (cell as? NSSearchFieldCell).map { $0.searchTextRect(forBounds: bounds).width } ?? .greatestFiniteMagnitude
            let full = NSAttributedString(string: placeholder, attributes: attributes)
            if full.size().width <= room {
                placeholderAttributedString = full
            } else {
                let short = Self.fitted(compactPlaceholder ?? placeholder, attributes: attributes, in: room)
                placeholderAttributedString = NSAttributedString(string: short, attributes: attributes)
            }
            fittedWidth = bounds.width
            if let clear = (cell as? NSSearchFieldCell)?.cancelButtonCell, let clearGlyph {
                clear.image = ToolbarSearchField.tinted(clearGlyph, colours.text)
                clear.alternateImage = ToolbarSearchField.translucentTinted(clearGlyph, colours.text.withAlphaComponent(Self.pressedClear))
                clear.imageScaling = .scaleNone
            }
            tintCaret(colours.text)
        }
        if let editor = currentEditor() {
            SetupEditorLine.tighten(editor, font: font)
        }
        needsDisplay = true
    }

    /// The clear button's ink while pressed.
    private static let pressedClear: CGFloat = 0.7

    /// The halo, the ring and the fill, or the fill and the edge at rest; the glyph; then the text and the clear button
    /// through the cell.
    override package func draw(_ dirtyRect: NSRect) {
        let metrics = SidebarFindFieldMetrics.self
        let box = metrics.box(in: bounds)
        let colours = palette(effectiveAppearance)
        if keyboardFocused {
            colours.halo.setFill()
            Self.band(around: box, from: metrics.ring, to: metrics.outset).fill()
            colours.ring.setFill()
            Self.band(around: box, from: 0, to: metrics.ring).fill()
        }
        let shape = NSBezierPath(roundedRect: box, xRadius: metrics.radius, yRadius: metrics.radius)
        colours.fill.setFill()
        shape.fill()
        if !keyboardFocused {
            let half = metrics.edge / 2
            let edge = NSBezierPath(roundedRect: box.insetBy(dx: half, dy: half), xRadius: metrics.radius - half, yRadius: metrics.radius - half)
            edge.lineWidth = metrics.edge
            colours.edge.setStroke()
            edge.stroke()
        }
        if let findGlyph {
            let glyph = ToolbarSearchField.tinted(findGlyph, variant == .conversations ? colours.text : colours.placeholder)
            glyph.draw(in: glyphRect(of: glyph.size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        super.draw(dirtyRect)
    }

    /// The find glyph's frame: its image centred in the 16 pt square `glyphInset` from the box's leading edge.
    package func glyphRect(of size: CGSize) -> CGRect {
        let metrics = SidebarFindFieldMetrics.self
        let box = metrics.box(in: bounds)
        let square = CGRect(x: box.minX + variant.glyphInset, y: box.midY - metrics.glyphSide / 2, width: metrics.glyphSide, height: metrics.glyphSide)
        let mirrored = HorizontalLayoutMirror(minX: box.minX, maxX: box.maxX, direction: userInterfaceLayoutDirection)(square)
        return CGRect(x: mirrored.midX - size.width / 2, y: mirrored.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// The band outside `box` from `inner` to `outer` points past it, its corners following the box's.
    private static func band(around box: CGRect, from inner: CGFloat, to outer: CGFloat) -> NSBezierPath {
        let radius = SidebarFindFieldMetrics.radius
        let path = NSBezierPath(roundedRect: box.insetBy(dx: -outer, dy: -outer), xRadius: radius + outer, yRadius: radius + outer)
        path.append(NSBezierPath(roundedRect: box.insetBy(dx: -inner, dy: -inner), xRadius: radius + inner, yRadius: radius + inner))
        path.windingRule = .evenOdd
        return path
    }

    /// Only the box takes clicks; the halo's reach passes them to what lies below. The point is in the superview's
    /// coordinates, where the box is the frame without the reach on every side.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        SidebarFindFieldMetrics.box(in: frame).contains(point) ? super.hitTest(point) : nil
    }

    /// Assistive applications see the box, not the halo's reach; AppKit's own frame until the host can place it.
    override package func accessibilityFrame() -> NSRect {
        screenFrame?(self, SidebarFindFieldMetrics.box(in: bounds)) ?? super.accessibilityFrame()
    }

    /// Takes the keyboard and draws the ring.
    override package func becomeFirstResponder() -> Bool {
        guard super.becomeFirstResponder() else { return false }
        setKeyboardFocused(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            tintCaret(palette(effectiveAppearance).text)
        }
        return true
    }

    /// Slack's caret takes the text's colour, not the accent. The cell's editor is its own, so no other field's caret
    /// changes.
    private func tintCaret(_ colour: NSColor) {
        (currentEditor() as? NSTextView)?.insertionPointColor = colour
    }

    /// Draws the ring while the field still has the keyboard once AppKit's end of editing is over.
    override package func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        setKeyboardFocused(currentEditor() != nil)
        if !keyboardFocused { leftField() }
    }

    /// Redraws when the keyboard came or went.
    private func setKeyboardFocused(_ focused: Bool) {
        guard keyboardFocused != focused else { return }
        keyboardFocused = focused
        needsDisplay = true
    }

    /// The field's action: a typed change or the clear button.
    @objc private func searched(_ sender: Any?) {
        changed(stringValue)
    }

    /// A change through the field editor or an assistive application.
    package func controlTextDidChange(_ notification: Notification) {
        changed(stringValue)
    }

    /// Escape clears the text first. A second Escape leaves the field. Down enters the list.
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.cancelOperation(_:)):
            if stringValue.isEmpty {
                leaveEmpty()
            } else {
                stringValue = ""
                changed("")
            }
            return true
        case #selector(NSResponder.moveDown(_:)):
            return moveMatch(1) || leaveDown()
        case #selector(NSResponder.moveUp(_:)):
            return moveMatch(-1)
        case #selector(NSResponder.insertNewline(_:)):
            return openMatch()
        default:
            return false
        }
    }
}

/// The find field's cell: the text after the glyph, one line high and centred on the box, edited in the same place;
/// the clear button 18 pt square 5 pt from the box's trailing edge; no search button.
package final class SidebarFindCell: MemberLookupCell {
    /// The variant of the field the cell draws.
    private var variant: SidebarFindField.Variant {
        (editedField as? SidebarFindField)?.variant ?? .conversations
    }

    /// The mirror of the box in `rect` in the cell's layout direction.
    private func mirror(in box: NSRect) -> HorizontalLayoutMirror {
        HorizontalLayoutMirror(minX: box.minX, maxX: box.maxX, direction: userInterfaceLayoutDirection)
    }

    /// Assistive applications read the whole placeholder, not the one cut to the field.
    override package func accessibilityPlaceholderValue() -> String? {
        (editedField as? SidebarFindField)?.placeholderString ?? super.accessibilityPlaceholderValue()
    }

    /// The text between the glyph and the clear button.
    override package func searchTextRect(forBounds rect: NSRect) -> NSRect {
        let metrics = SidebarFindFieldMetrics.self
        let box = metrics.box(in: rect)
        let font = font ?? .systemFont(ofSize: NSFont.systemFontSize)
        let line = (font.ascender - font.descender + font.leading).rounded(.up)
        let start = box.minX + variant.textInset
        let end = box.maxX - metrics.clearTrailing - metrics.clearSide - metrics.clearGap
        let text = NSRect(x: start, y: box.minY + ((box.height - line) / 2).rounded(), width: max(end - start, 0), height: line)
        return mirror(in: box)(text)
    }

    /// The clear button, 18 pt square, 5 pt from the box's trailing edge.
    override package func cancelButtonRect(forBounds rect: NSRect) -> NSRect {
        let metrics = SidebarFindFieldMetrics.self
        let box = metrics.box(in: rect)
        let side = metrics.clearSide
        let clear = NSRect(x: box.maxX - metrics.clearTrailing - side, y: box.minY + ((box.height - side) / 2).rounded(), width: side, height: side)
        return mirror(in: box)(clear)
    }
}
