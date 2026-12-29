public import AppKit

/// The field's color roles in the toolbar and expanded suggestions panel.
package struct ToolbarSearchPalette {
    /// Idle field fill.
    package let band: NSColor
    /// Idle query ink.
    package let query: NSColor
    /// Idle placeholder and magnifier ink.
    package let hint: NSColor
    /// Expanded query ink.
    package let body: NSColor
    /// Expanded placeholder and marks, plus the unresolved token underline.
    package let meta: NSColor
    /// Idle clear affordance ink.
    package let clearInk: NSColor
    /// Resolved query token fill.
    package let tokenFill: NSColor
    /// Query token ink.
    package let tokenInk: NSColor

    /// Connects the library field to the host theme.
    package init(band: NSColor, query: NSColor, hint: NSColor, body: NSColor, meta: NSColor, clearInk: NSColor, tokenFill: NSColor, tokenInk: NSColor) {
        self.band = band
        self.query = query
        self.hint = hint
        self.body = body
        self.meta = meta
        self.clearInk = clearInk
        self.tokenFill = tokenFill
        self.tokenInk = tokenInk
    }
}

/// Supplies host appearance and editing policy to the toolbar search field.
package struct ToolbarSearchStyle {
    /// Font when the field is idle in the band.
    let font: NSFont
    /// Font when the field is expanded.
    let expandedFont: NSFont
    /// Search magnifier.
    let glyph: NSImage?
    /// Native cancel button image.
    let clearGlyph: NSImage?
    /// The magnifier and the clear button's image in the panel's editor row; nil keeps the band's.
    let expandedGlyph: NSImage?
    let expandedClear: NSImage?
    /// Resolves colors in the view's appearance.
    let palette: @MainActor (NSAppearance) -> ToolbarSearchPalette
    /// Locates the host's window to match its native field editor.
    let window: @MainActor (NSView) -> NSWindow?
    /// Connects the field to the host's appearance and edit path.
    package init(
        font: NSFont, expandedFont: NSFont, glyph: NSImage?, clearGlyph: NSImage?, expandedGlyph: NSImage? = nil, expandedClear: NSImage? = nil,
        palette: @escaping @MainActor (NSAppearance) -> ToolbarSearchPalette, window: @escaping @MainActor (NSView) -> NSWindow? = { _ in nil }
    ) {
        self.expandedGlyph = expandedGlyph
        self.expandedClear = expandedClear
        self.font = font
        self.expandedFont = expandedFont
        self.glyph = glyph
        self.clearGlyph = clearGlyph
        self.palette = palette
        self.window = window
    }
}

/// The band field's cell: no search button (the field draws its glyph), the text 31 pt in and centred on the field's
/// height, the cancel button at the trailing end, each measured from the field's leading edge, which is its right edge
/// in a right-to-left language. The typed query is edited in the same rect the placeholder is drawn in: the unbezelled
/// field hands its editor the whole field, so the cell places it. The same token layout draws focused and idle text.
package final class SearchTokenFieldCell: AccessibleSearchCell {
    /// The mirror of `rect` in the cell's layout direction, which the field gives it.
    private func mirror(in rect: NSRect) -> HorizontalLayoutMirror {
        HorizontalLayoutMirror(minX: rect.minX, maxX: rect.maxX, direction: userInterfaceLayoutDirection)
    }

    /// Whether the field draws as the panel's editor row.
    private var inPanel: Bool {
        (editedField as? ToolbarSearchField)?.drawsAsPanelRow ?? false
    }

    /// The panel row's clear image, when the field has one.
    private var panelClear: NSImage? {
        inPanel ? (editedField as? ToolbarSearchField)?.style.expandedClear : nil
    }

    /// Leave space for the filter control only in a search.
    private var clearTrailing: CGFloat {
        (editedField as? ToolbarSearchField)?.draftGlyph == nil ? ToolbarSearchMetrics.expandedClearTrailing : ToolbarSearchMetrics.expandedGlyphInset
    }

    /// The text between the glyph and the cancel button, one line high and centred.
    override package func searchTextRect(forBounds rect: NSRect) -> NSRect {
        let font = font ?? (editedField as? ToolbarSearchField)?.style.font ?? NSFont.systemFont(ofSize: ToolbarSearchMetrics.font)
        let line = (font.ascender - font.descender + font.leading).rounded(.up)
        let inset = inPanel ? ToolbarSearchMetrics.expandedTextInset : ToolbarSearchField.textInset
        let reach = panelClear.map { $0.size.width + clearTrailing } ?? ToolbarSearchMetrics.clearReach
        let width = max(rect.width - inset - reach - ToolbarSearchMetrics.clearGap, 0)
        let drop = inPanel ? ToolbarSearchMetrics.expandedTextDrop : 0
        return mirror(in: rect)(NSRect(x: rect.minX + inset, y: rect.minY + ((rect.height - line) / 2).rounded() + drop, width: width, height: line))
    }

    /// The text rect of the field's bounds, whatever frame AppKit proposed (the field's bounds, or the text rect
    /// already), so the editor takes the text rect exactly once.
    private func editingRect(in controlView: NSView) -> NSRect {
        searchTextRect(forBounds: controlView.bounds)
    }

    /// No search button: the field draws the glyph.
    override package func searchButtonRect(forBounds rect: NSRect) -> NSRect {
        .zero
    }

    /// The cancel button, 16 pt, 6 pt from the trailing edge.
    override package func cancelButtonRect(forBounds rect: NSRect) -> NSRect {
        if let clear = panelClear {
            let size = clear.size
            return mirror(in: rect)(NSRect(
                x: rect.maxX - clearTrailing - size.width, y: rect.minY + ((rect.height - size.height) / 2).rounded(),
                width: size.width, height: size.height))
        }
        let side = ToolbarSearchMetrics.clearSide
        return mirror(in: rect)(NSRect(x: rect.maxX - ToolbarSearchMetrics.clearReach, y: rect.minY + ((rect.height - side) / 2).rounded(), width: side, height: side))
    }

    /// The editor of a click into the field, never narrower than the field's text area (`keepWide`).
    override package func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: editingRect(in: controlView), in: controlView, editor: textObj, delegate: delegate, event: event)
        keepWide(textObj, in: controlView)
    }

    /// The editor of focus moved into the field, never narrower than the field's text area (`keepWide`).
    override package func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: editingRect(in: controlView), in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
        keepWide(textObj, in: controlView)
    }

    /// Keeps the token editor at least as wide as the field's text area, as AppKit's own editor is: it grows with its
    /// text, and focused on an empty field it shrank to nothing, so a query written into the field while it held the
    /// focus (Find in Conversation's `in:` clause) drew nowhere.
    private func keepWide(_ editor: NSText, in controlView: NSView) {
        guard let editor = editor as? SearchTokenFieldEditor else {
            return
        }
        editor.leastWidth = searchTextRect(forBounds: controlView.bounds).width
    }

    /// The field's own editor, set up as the window's field editor is.
    override package func fieldEditor(for controlView: NSView) -> NSTextView? {
        guard let field = editedField as? ToolbarSearchField, controlView === field else {
            return super.fieldEditor(for: controlView)
        }
        if let window = field.style.window(field), let standard = window.fieldEditor(true, for: nil) as? NSTextView, standard !== field.editor {
            field.editor.match(standard)
        }
        return field.editor
    }

    /// The text and its tokens through the token layout while the field is idle and holds a token or a prefix;
    /// AppKit's own drawing otherwise, and always while the field is edited (the editor draws the text then).
    override package func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard let field = editedField as? ToolbarSearchField, field.currentEditor() == nil, !field.tokens.isEmpty || !field.idlePrefix.isEmpty,
            !stringValue.isEmpty
        else {
            super.drawInterior(withFrame: cellFrame, in: controlView)
            return
        }
        if let cancel = cancelButtonCell {
            cancel.draw(withFrame: cancelButtonRect(forBounds: cellFrame), in: controlView)
        }
        field.drawIdleQuery(in: cellFrame)
    }
}

/// The band's search field (Slack's title-bar search, [C63]): a flat 28 pt field with 6 pt corners in
/// `bandSearchFill` over the band, the ink of a 13.5 pt `magnifyingglass` (13 pt square, as Slack's) 9 pt from its
/// leading edge and the placeholder's or query's ink 31.5 pt from it in 13 pt Lato, the placeholder in `railLabel`
/// and the query in `railGlyph`, as measured on shell/002. In a right-to-left language the field mirrors: the
/// magnifier 9 pt from its right edge, the text aligned to the right 31.5 pt from it, the clear button at its left end.
/// The focus ring follows the field's corners. The field draws modifier clauses as tokens while keeping their text,
/// selection, undo and accessibility intact. Its band and suggestions row use the same native editor.
open class ToolbarSearchField: NSSearchField {
    /// What the query's clauses are: the parser's answer for the text now. None by default.
    package var tokenizer: (String) -> [SearchFieldToken] = { _ in [] } {
        didSet { refreshTokens() }
    }
    /// The tokens drawn now, as `tokenizer` answered for the text now and `SearchFieldToken.fitting` kept.
    package private(set) var tokens: [SearchFieldToken] = []
    /// Pictures to draw in the visible query, supplied by the window that knows its named rooms.
    package var queryBadges: (String) -> [Int: NSImage] = { _ in [:] }
    /// The field's own field editor.
    package let editor = SearchTokenFieldEditor()

    /// The field's corner radius.
    package static let radius = ToolbarSearchMetrics.radius
    /// The text cell's inset from the leading edge: the cell draws its text 2.5 pt further in, so the placeholder's ink
    /// starts 31.5 pt in.
    package static let textInset = ToolbarSearchMetrics.textInset
    /// The magnifier's image inset from the leading edge: the symbol's own 1.5 pt of padding puts its ink 9 pt in.
    package static let glyphInset = ToolbarSearchMetrics.glyphInset
    /// Resolves fonts, colors and platform callbacks supplied by the host.
    let style: ToolbarSearchStyle

    /// `image` drawn in `colour` wherever it has ink: a template image, symbol or not, in one colour.
    package static func tinted(_ image: NSImage, _ colour: NSColor) -> NSImage {
        let tinted = NSImage(size: image.size, flipped: false) { @Sendable rect in
            image.draw(in: rect)
            colour.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        tinted.accessibilityDescription = image.accessibilityDescription
        return tinted
    }

    /// `image` in `colour` with the colour's alpha kept: the ink filled with the opaque colour, then drawn at the
    /// colour's alpha, so what is under the image shows through, as it does through Slack's cross on the band field.
    /// `tinted` mixes a translucent colour with the image's own ink instead, which turns translucent white into an
    /// opaque grey.
    package static func translucentTinted(_ image: NSImage, _ colour: NSColor) -> NSImage {
        let opaque = tinted(image, colour.withAlphaComponent(ToolbarSearchMetrics.opaqueInkOpacity))
        let alpha = colour.alphaComponent
        let shown = NSImage(size: image.size, flipped: false) { @Sendable rect in
            opaque.draw(in: rect, from: .zero, operation: .sourceOver, fraction: alpha)
            return true
        }
        shown.accessibilityDescription = image.accessibilityDescription
        return shown
    }

    /// The placeholder, kept to draw in the field's colours.
    private var placeholder = ""

    /// A completion the editor draws after the caret in the placeholder's ink while it ends the text; empty for none.
    package var completion = "" {
        didSet {
            if completion != oldValue { applyColours() }
        }
    }

    /// Words drawn before the query, in its ink, while the field is idle and holds text; the value stays the query.
    package var idlePrefix = "" {
        didSet {
            if idlePrefix != oldValue { applyColours() }
        }
    }

    /// The tracking of the prefix's last character, its space, which Slack's sets a little tighter than Lato's.
    static let prefixSpaceKern: CGFloat = -0.5

    /// `text` as a prefix in `attributes`, its last character at `prefixSpaceKern`.
    static func prefix(_ text: String, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let shown = NSMutableAttributedString(string: text, attributes: attributes)
        if shown.length > 0 { shown.addAttribute(.kern, value: prefixSpaceKern, range: NSRange(location: shown.length - 1, length: 1)) }
        return shown
    }

    /// Whether the editor draws `idlePrefix` too, as while the field keeps the keyboard with its suggestions closed.
    package var editorShowsPrefix = false {
        didSet {
            if editorShowsPrefix != oldValue { applyColours() }
        }
    }

    /// A message started in the switcher uses the full row while its destination is chosen.
    package var draftGlyph: NSImage? {
        didSet {
            needsDisplay = true
            fitEditor()
        }
    }

    /// Whether the field draws as the first row of the suggestions panel (DESIGN.md 3.6.8.2): no fill,
    /// the panel's surface behind it, the query in `bodyText`, the placeholder, magnifier and cross in `metaText`, as
    /// Slack's field reads once it has grown into its panel (`search/005`, `search/008`). The keyboard focus ring
    /// stays on the editor while the highlighted suggestion moves independently.
    package var drawsAsPanelRow = false {
        didSet {
            applyColours()
            if drawsAsPanelRow != oldValue { fitEditor() }
        }
    }

    /// An empty field with its own token cell and editor.
    package init(style: ToolbarSearchStyle, height: CGFloat, identifier: NSUserInterfaceItemIdentifier?) {
        self.style = style
        super.init(frame: CGRect(x: 0, y: 0, width: ToolbarSearchMetrics.initialWidth, height: height))
        let searchCell = SearchTokenFieldCell(textCell: "")
        cell = searchCell
        searchCell.editedField = self
        cell?.userInterfaceLayoutDirection = userInterfaceLayoutDirection
        isBezeled = false
        isBordered = false
        drawsBackground = false
        isEditable = true
        isSelectable = true
        focusRingType = .exterior
        font = style.font
        usesSingleLineMode = true
        cell?.wraps = false
        cell?.isScrollable = true
        self.identifier = identifier
        applyColours()
        editor.markedTextChanged = { [weak self] in self?.refreshTokens() }
        editor.tokenLayout.charactersEdited = { [weak self] in self?.editorTextEdited() }
    }

    /// Fields are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// The placeholder string, drawn in `railLabel`.
    override public var placeholderString: String? {
        get { placeholder }
        set {
            placeholder = newValue ?? ""
            applyColours()
        }
    }

    /// Colours follow the appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColours()
    }

    /// The clear button's ink: `secondaryInk`, fixed for the field's appearance and drawn with its alpha
    /// (`translucentTinted`), so the cross is light on the aubergine field in both appearances and lets the field show
    /// through as Slack's does (the system's cross follows the window's light appearance and drew dark on the band).
    package private(set) var clearInk: NSColor = .clear

    /// A new width while the field is edited: its editor and the clip AppKit holds it in keep to the text area of the
    /// field's own width. The field widens for its suggestions as it takes the keyboard and narrows after Return while it
    /// keeps it, and the editor stayed as wide as the wide field: a right-to-left window's query, aligned to the editor's
    /// far end, then lay past the field's edge and the field looked empty (V3N-6).
    override public func setFrameSize(_ newSize: NSSize) {
        let changed = newSize.width != frame.width
        super.setFrameSize(newSize)
        if changed { fitEditor() }
    }

    /// Keeps the editor and its clip to the text area of the field's width and row.
    private func fitEditor() {
        guard currentEditor() === editor, let cell = cell as? SearchTokenFieldCell else {
            return
        }
        let area = cell.searchTextRect(forBounds: bounds)
        editor.leastWidth = area.width
        // AppKit holds the editor in a clip view of the field; the property itself is unowned, so it is read by key.
        if let clip = editor.value(forKey: "superview") as? NSView, clip !== self, clip.isDescendant(of: self) {
            clip.frame = area
        }
        editor.setFrameSize(NSSize(width: area.width, height: editor.frame.height))
        editor.sizeToFit()
        revealCaret()
    }

    /// Changing the field's width resets the native clip view to the start of the query.
    /// Follow an insertion point only, leaving selections and input method composition to AppKit.
    private func revealCaret() {
        guard currentEditor() === editor, !editor.hasMarkedText() else { return }
        let range = editor.selectedRange()
        if range.length == 0, range.location <= editor.tokenStorage.length {
            editor.scrollRangeToVisible(range)
        }
    }

    /// The direction changed: the magnifier, the text and the clear button take the mirrored places.
    override public var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            cell?.userInterfaceLayoutDirection = userInterfaceLayoutDirection
            applyColours()
        }
    }

    /// The query's and the placeholder's alignment: the field's leading edge, the right one in a right-to-left
    /// language.
    package var textAlignment: NSTextAlignment {
        userInterfaceLayoutDirection == .rightToLeft ? .right : .natural
    }

    /// The query and placeholder colours in the field's appearance, aligned to its leading edge, and the clear button's
    /// cross in the secondary ink.
    private func applyColours() {
        alignment = textAlignment
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = textAlignment
        let row = drawsAsPanelRow
        let queryFont = row ? style.expandedFont : style.font
        if font != queryFont {
            font = queryFont
            if currentEditor() === editor {
                editor.font = queryFont
            }
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let palette = style.palette(effectiveAppearance)
            let query = row ? palette.body : palette.query
            let hint = row ? palette.meta : palette.hint
            textColor = query
            if currentEditor() === editor, editor.textColor != query {
                editor.textColor = query
            }
            placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.font: queryFont, .foregroundColor: hint, .paragraphStyle: paragraph])
            editor.completion = completion.isEmpty ? nil : NSAttributedString(string: completion, attributes: [.font: queryFont, .foregroundColor: hint])
            let leads = editorShowsPrefix && !idlePrefix.isEmpty && userInterfaceLayoutDirection != .rightToLeft
            editor.lead = leads ? Self.prefix(idlePrefix, attributes: [.font: queryFont, .foregroundColor: query]) : nil
        }
        clearInk = row ? style.palette(effectiveAppearance).meta : style.palette(effectiveAppearance).clearInk
        if let clear = (cell as? NSSearchFieldCell)?.cancelButtonCell, let symbol = row ? style.expandedClear ?? style.clearGlyph : style.clearGlyph {
            clear.image = Self.translucentTinted(symbol, clearInk)
            clear.alternateImage = Self.translucentTinted(symbol, clearInk.withAlphaComponent(ToolbarSearchMetrics.pressedClearOpacity))
            clear.imageScaling = .scaleNone
        }
        if currentEditor() === editor { styleEditor(tokens) }
        needsDisplay = true
    }

    /// The fill and the glyph, then the text over them.
    override public func draw(_ dirtyRect: NSRect) {
        let shape = viewport(in: bounds).outline
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let palette = style.palette(effectiveAppearance)
            if !drawsAsPanelRow {
                palette.band.setFill()
                shape.fill()
            }
            if let symbol = drawsAsPanelRow ? draftGlyph ?? style.expandedGlyph ?? style.glyph : style.glyph {
                let ink = drawsAsPanelRow ? palette.meta : palette.hint
                let glyph = Self.tinted(symbol, ink)
                glyph.draw(in: glyphRect(of: glyph.size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
        }
        super.draw(dirtyRect)
        // The editor's lead, drawn here under the editor: the editor's own drawing left of its text does not show.
        if currentEditor() === editor, let lead = editor.lead, let origin = editor.leadOrigin {
            let viewport = viewport(in: bounds)
            let area = (cell as? NSSearchFieldCell)?.searchTextRect(forBounds: bounds) ?? bounds
            viewport.drawIdleText(in: area) {
                lead.draw(at: editor.convert(origin, to: self))
            }
        }
    }

    /// Where the magnifier's image of `size` is drawn: `glyphInset` from the field's leading edge, centred on its height.
    package func glyphRect(of size: CGSize) -> CGRect {
        let inset = drawsAsPanelRow && style.expandedGlyph != nil ? ToolbarSearchMetrics.expandedGlyphInset : Self.glyphInset
        return HorizontalLayoutMirror(self)(CGRect(x: inset, y: ((bounds.height - size.height) / 2).rounded(), width: size.width, height: size.height))
    }

    /// The focus ring hugs the rounded field.
    override public func drawFocusRingMask() {
        viewport(in: bounds).outline.fill()
    }

    override public var focusRingMaskBounds: NSRect {
        bounds
    }

    /// The shared C63 outline for the background, query clip and focus ring.
    private func viewport(in frame: CGRect) -> SearchFieldViewport {
        SearchFieldViewport(frame: frame, radius: Self.radius)
    }

    /// The editor's text changed by any path: it draws the tokens of the text it now holds, and while it edits the field
    /// those are the field's tokens. A value set while the field is edited reaches the editor without a text change the
    /// field hears of (AppKit ends and restarts the editing around it), and was drawn without its tokens.
    private func editorTextEdited() {
        let text = editor.tokenStorage.string
        let found = SearchFieldToken.fitting(tokenizer(text), length: (text as NSString).length)
        styleEditor(found)
        editor.tokenLayout.badges = queryBadges(text)
        if currentEditor() === editor {
            tokens = found
            needsDisplay = true
        }
    }

    /// The text the tokens are of: the editor's while the field is edited, else the field's value.
    package var currentText: String {
        (currentEditor() as? NSTextView)?.string ?? stringValue
    }

    /// The field's value; setting it draws the tokens of the new text and keeps the editor's selection where it fits.
    override public var stringValue: String {
        get { super.stringValue }
        set {
            let selection = (currentEditor() as? NSTextView)?.selectedRange()
            super.stringValue = newValue
            if let selection, selection.location != NSNotFound, currentEditor() === editor {
                let length = editor.tokenStorage.length
                let start = min(selection.location, length)
                editor.setSelectedRange(NSRange(location: start, length: min(selection.length, length - start)))
            }
            refreshTokens()
        }
    }

    /// Each edit (typing, deleting, pasting, an undo, the input method's marked text, a client's insertion) draws the
    /// tokens of the text it leaves.
    override public func textDidChange(_ notification: Notification) {
        super.textDidChange(notification)
        refreshTokens()
        revealCaret()
    }

    /// The editing ended: the idle drawing takes over with the tokens of the text kept.
    override public func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        editor.editingHistory?.removeAllActions()
        refreshTokens()
    }

    /// Focus came in: the editor draws the tokens of the text it was handed.
    override public func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        refreshTokens()
        return became
    }

    /// Refreshes the token appearance without changing the editor's text.
    private func styleEditor(_ tokens: [SearchFieldToken]) {
        let palette = style.palette(effectiveAppearance)
        editor.show(tokens, fill: palette.tokenFill, ink: palette.tokenInk, unresolvedInk: palette.tokenInk)
    }

    /// Asks `tokenizer` about the text now and draws its answer, in the editor while one edits the field.
    package func refreshTokens() {
        let text = currentText
        tokens = SearchFieldToken.fitting(tokenizer(text), length: (text as NSString).length)
        if currentEditor() === editor {
            styleEditor(tokens)
            editor.tokenLayout.badges = queryBadges(text)
        }
        needsDisplay = true
    }

    /// Redraws the conversation images in both modes without editing the query or touching the selection.
    package func refreshBadges() {
        if currentEditor() === editor {
            editor.tokenLayout.badges = queryBadges(currentText)
            editor.needsDisplay = true
        } else {
            editor.tokenLayout.badges = [:]
        }
        needsDisplay = true
    }

    /// Lays out the idle query as one truncating line while preserving its plain text storage.
    package func idleLayout(in cellFrame: NSRect) -> (
        storage: NSTextStorage, layout: SearchTokenLayoutManager, container: NSTextContainer, origin: CGPoint, viewport: CGRect
    ) {
        let text = stringValue
        let palette = style.palette(effectiveAppearance)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = textAlignment
        paragraph.lineBreakMode = .byTruncatingTail
        let base: [NSAttributedString.Key: Any] = [
            .font: font ?? style.font, .foregroundColor: textColor ?? NSColor.textColor, .paragraphStyle: paragraph,
        ]
        let rect = (cell as? NSSearchFieldCell)?.searchTextRect(forBounds: cellFrame) ?? cellFrame
        let inset = editor.textContainerInset
        let viewport = viewport(in: cellFrame)
        let container = viewport.idleContainer(in: rect, inset: inset.width, padding: SearchTokenLook.padding)
        let lead = (idlePrefix as NSString).length
        let leadWidth = lead == 0 ? 0 : (idlePrefix as NSString).size(withAttributes: base).width
        let usableWidth = container.size.width - (SearchTokenLook.padding + SearchTokenLook.sidePadding) * 2 - leadWidth
        let fitted = idleQuery(text, width: usableWidth, attributes: base)
        let shown = (
            text: idlePrefix + fitted.text,
            tokens: fitted.tokens.map { SearchFieldToken(range: NSRange(location: $0.range.location + lead, length: $0.range.length), kind: $0.kind) },
            prefixLength: fitted.prefixLength
        )
        let storage = NSTextStorage(string: shown.text, attributes: base)
        if lead > 0 { storage.addAttribute(.kern, value: Self.prefixSpaceKern, range: NSRange(location: lead - 1, length: 1)) }
        for token in shown.tokens {
            storage.addAttributes(SearchTokenLook.attributes(of: token.kind, ink: palette.tokenInk, unresolvedInk: palette.tokenInk), range: token.range)
        }
        let layout = SearchTokenLayoutManager()
        layout.tokens = shown.tokens
        layout.badges = Dictionary(uniqueKeysWithValues: queryBadges(text).filter { $0.key < shown.prefixLength }.map { ($0.key + lead, $0.value) })
        layout.length = storage.length
        layout.fill = palette.tokenFill
        layout.unresolvedInk = palette.tokenInk
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        let origin = CGPoint(x: rect.minX + inset.width, y: rect.minY + inset.height + max((rect.height - used.height) / 2 - inset.height, 0))
        return (storage, layout, container, origin, viewport.textClip(in: rect))
    }

    /// Collapse whole filters, preserving free text even when it comes after a filter.
    /// The editor and accessible field keep the complete original query.
    private func idleQuery(_ text: String, width: CGFloat, attributes: [NSAttributedString.Key: Any]) -> (
        text: String, tokens: [SearchFieldToken], prefixLength: Int
    ) {
        let original = text as NSString
        let fitting = SearchFieldToken.fitting(tokens, length: original.length)
        func fits(_ value: String) -> Bool { (value as NSString).size(withAttributes: attributes).width <= width }
        if fitting.isEmpty || fits(text) { return (text, fitting, original.length) }

        var suffix = ""
        var unresolved = 0
        var next = original.length
        for count in fitting.indices.reversed() {
            let token = fitting[count]
            let start = NSMaxRange(token.range)
            let words = original.substring(with: NSRange(location: start, length: next - start)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty { suffix = suffix.isEmpty ? words : words + " " + suffix }
            if token.kind == .notFound { unresolved += 1 }
            let end = fitting[count].range.location
            next = end
            let prefix = original.substring(to: end).replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
            let remaining = fitting.count - count
            let filters = remaining == 1 ? "+1 filter" : "+\(remaining) filters"
            let detail = unresolved > 0 ? filters + " · \(unresolved) unresolved" : filters
            let terms = [prefix, suffix].filter { !$0.isEmpty }.joined(separator: " ")
            let candidate = terms.isEmpty ? detail : terms + "  " + detail
            if fits(candidate) { return (candidate, Array(fitting.prefix(count)), end) }
            if count == 0 && !terms.isEmpty {
                let brief = terms + "  +\(remaining)"
                return (fits(brief) ? brief : terms, [], 0)
            }
        }
        let count = fitting.count
        return (count == 1 ? "1 filter" : "\(count) filters", [], 0)
    }

    /// Draws the idle text, badges and token fills only in the lane between the magnifier and clear button.
    func drawIdleQuery(in frame: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let idle = idleLayout(in: frame)
            let glyphs = idle.layout.glyphRange(for: idle.container)
            viewport(in: frame).drawIdleText(in: idle.viewport) {
                idle.layout.drawBackground(forGlyphRange: glyphs, at: idle.origin)
                idle.layout.drawGlyphs(forGlyphRange: glyphs, at: idle.origin)
            }
            withExtendedLifetime(idle.storage) {}
        }
    }

    /// Where each token's fill is drawn now, in the field's coordinates.
    package var tokenShapes: [CGRect] {
        if currentEditor() === editor {
            let origin = editor.textContainerOrigin
            return SearchTokenLook.shapes(of: tokens, in: editor.tokenLayout, length: editor.tokenStorage.length, at: origin).map {
                editor.convert($0, to: self)
            }
        }
        let idle = idleLayout(in: bounds)
        defer { withExtendedLifetime(idle.storage) {} }
        return SearchTokenLook.shapes(of: idle.layout.tokens, in: idle.layout, length: idle.storage.length, at: idle.origin)
            .map { $0.intersection(idle.viewport) }.filter { !$0.isEmpty }
    }
}
