package import AppKit

/// What a token-like clause of the search field's query names (DESIGN.md 3.6.1, C63; the query language's modifiers,
/// Q10 to Q13): the drawing is the same for the four that resolve; one whose value names nothing (S7) is drawn with a
/// dotted underline instead of the fill.
nonisolated package enum SearchFieldTokenKind: Sendable, Equatable, CaseIterable {
    /// `from:`, `with:`: a person.
    case person
    /// `in:`: a conversation.
    case conversation
    /// `before:`, `after:`, `on:`, `during:`: a date.
    case date
    /// `has:`, `is:` and any other modifier.
    case other
    /// A modifier whose value resolves to nothing.
    case notFound
}

/// A clause of the query the field draws token-like: its characters, as a UTF-16 range of the field's text, and what it
/// names. The parser of the query language hands these over; the field never parses.
nonisolated package struct SearchFieldToken: Sendable, Equatable {
    /// The clause's characters in the field's text.
    package let range: NSRange
    /// What it names.
    package let kind: SearchFieldTokenKind

    /// The clause of `kind` over `range`.
    package init(range: NSRange, kind: SearchFieldTokenKind) {
        self.range = range
        self.kind = kind
    }

    /// `tokens` that fit a text of `length` UTF-16 units, in order, each starting after the one before ends: a range
    /// past the text's end (a parse of an older text) or one overlapping an earlier token is left out, so a stale or
    /// faulty answer is drawn as plain text and never reaches the layout out of bounds.
    package static func fitting(_ tokens: [SearchFieldToken], length: Int) -> [SearchFieldToken] {
        var kept: [SearchFieldToken] = []
        for token in tokens.sorted(by: { $0.range.location < $1.range.location }) {
            let range = token.range
            guard range.location != NSNotFound, range.length > 0, range.location >= 0, NSMaxRange(range) <= length,
                range.location >= (kept.last.map { NSMaxRange($0.range) } ?? 0)
            else {
                continue
            }
            kept.append(token)
        }
        return kept
    }
}

/// How a token is drawn (C63, DESIGN.md 3.6.8.1): `searchTokenText` ink on a `searchTokenFill` shape of radius 3 behind
/// the clause's glyphs; an unresolved clause drawn the same, with a dotted `metaText` underline instead of the fill.
@MainActor
enum SearchTokenLook {
    /// The fill's corner radius.
    nonisolated static let radius: CGFloat = 3
    /// How far the fill reaches past the clause's glyphs on each side, as Slack's chip does (`search/016`): drawn outside
    /// the glyph bounds, so no glyph and no caret position moves.
    nonisolated static let sidePadding: CGFloat = 2
    /// The text container's line fragment padding, the field editor's and the idle layout's alike.
    nonisolated static let padding: CGFloat = 2

    /// The attributes drawn over a token of `kind`, as temporary attributes of the field editor's layout or attributes
    /// of the idle layout: never written into the field's text.
    static func attributes(of kind: SearchFieldTokenKind) -> [NSAttributedString.Key: Any] {
        switch kind {
        case .person, .conversation, .date, .other:
            [.foregroundColor: FabricColor.color(.searchTokenText)]
        case .notFound:
            [
                .foregroundColor: FabricColor.color(.searchTokenText), .underlineStyle: NSUnderlineStyle([.single, .patternDot]).rawValue,
                .underlineColor: FabricColor.color(.metaText),
            ]
        }
    }

    /// The keys `attributes(of:)` sets, which are taken off again where a token no longer lies.
    static let keys: [NSAttributedString.Key] = [.foregroundColor, .underlineStyle, .underlineColor]

    /// The shapes behind the tokens of `layout`, a text of `length` UTF-16 units, that take a fill, in the coordinates of
    /// `origin`'s view: the bounding rectangle of the clause's glyphs on the field's one line, `sidePadding` wider on
    /// each side.
    nonisolated static func shapes(of tokens: [SearchFieldToken], in layout: NSLayoutManager, length: Int, at origin: CGPoint) -> [CGRect] {
        guard let container = layout.textContainers.first else {
            return []
        }
        return tokens.compactMap { token in
            guard token.kind != .notFound, token.range.length > 0, NSMaxRange(token.range) <= length else {
                return nil
            }
            let first = layout.glyphIndexForCharacter(at: token.range.location)
            let last = layout.glyphIndexForCharacter(at: NSMaxRange(token.range) - 1)
            let glyphs = NSRange(location: first, length: max(last + 1 - first, 0))
            return layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: -sidePadding, dy: 0)
        }
    }
}

/// The layout of the field's text, while it is edited and while it is idle: before the glyphs and the selection, it
/// fills each resolved token's shape (`SearchTokenLook`). `NSLayoutManager` is not main-actor isolated, so neither is
/// this subclass; the field hands it the tokens and the fill from the main actor, where AppKit also draws.
nonisolated final class SearchTokenLayoutManager: NSLayoutManager {
    /// The tokens of the text laid out.
    var tokens: [SearchFieldToken] = []
    /// The tokens' fill, `searchTokenFill`, set by the field.
    var fill: NSColor = .clear
    /// The length of the text laid out, set by the field with the tokens.
    var length = 0
    /// The symbols and avatar pictures in the displayed query, keyed by their character slot.
    var badges: [Int: NSImage] = [:]
    /// Called after the layout took an edit of its text's characters, by any path: typing, an undo, or the field's value
    /// set while it is edited, which AppKit hands the editor without a text change the field hears of. The field draws
    /// the tokens of the text the editor now holds (`SearchTokenField.editorTextEdited`).
    var charactersEdited: @MainActor @Sendable () -> Void = {}

    /// Takes an edit of the text, then reports a change of its characters: the temporary attributes of the edited range
    /// are AppKit's to drop here, so the tokens are drawn again after it, not before.
    override func processEditing(
        for textStorage: NSTextStorage, edited editMask: NSTextStorageEditActions, range newCharRange: NSRange, changeInLength delta: Int,
        invalidatedRange invalidatedCharRange: NSRange
    ) {
        super.processEditing(for: textStorage, edited: editMask, range: newCharRange, changeInLength: delta, invalidatedRange: invalidatedCharRange)
        guard editMask.contains(.editedCharacters) else {
            return
        }
        let edited = charactersEdited
        MainActor.assumeIsolated {
            edited()
        }
    }

    /// The token fills, then the backgrounds AppKit draws (the selection among them, so a selected token shows as
    /// selected).
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        let shapes = SearchTokenLook.shapes(of: tokens, in: self, length: length, at: origin)
        if !shapes.isEmpty {
            fill.setFill()
            for shape in shapes {
                NSBezierPath(roundedRect: shape, xRadius: SearchTokenLook.radius, yRadius: SearchTokenLook.radius).fill()
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }

    /// Places the search scope's lock or avatar in the inline space reserved for it.
    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        guard let container = textContainers.first else {
            return
        }
        for (index, image) in badges where index < length {
            let glyph = glyphIndexForCharacter(at: index)
            guard NSLocationInRange(glyph, glyphsToShow) else {
                continue
            }
            let rect = boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            image.draw(in: CGRect(
                x: origin.x + rect.midX - image.size.width / 2, y: origin.y + rect.midY - image.size.height / 2,
                width: image.size.width, height: image.size.height))
        }
    }
}

/// The search field's own field editor: AppKit's text view over a TextKit 1 layout of its own (`SearchTokenLayoutManager`),
/// configured as the window's field editor is. The tokens are the layout's temporary attributes and its background
/// fills, so the text storage, the string, the selection, undo, the input method's marked text and what VoiceOver
/// reads are the plain text, untouched.
final class SearchTokenFieldEditor: NSTextView {
    /// The layout that draws the tokens.
    let tokenLayout: SearchTokenLayoutManager
    /// The editor's text, held here: the text view's own references to it are unowned.
    let tokenStorage: NSTextStorage
    /// The editor's text container, held here.
    let tokenContainer: NSTextContainer

    /// An editor over a TextKit 1 layout of its own.
    init() {
        let storage = NSTextStorage()
        let layout = SearchTokenLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = SearchTokenLook.padding
        layout.addTextContainer(container)
        tokenLayout = layout
        tokenStorage = storage
        tokenContainer = container
        super.init(frame: .zero, textContainer: container)
        isFieldEditor = true
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        usesFontPanel = false
        isHorizontallyResizable = true
        isVerticallyResizable = false
        container.widthTracksTextView = false
    }

    /// Editors are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The least width the editor takes, the field's text area (`SearchTokenFieldCell.keepWide`): it grows with its text,
    /// and AppKit sizes it to its text again after each change of it and of the field's value.
    var leastWidth: CGFloat = 0 {
        didSet {
            if frame.width < leastWidth {
                setFrameSize(frame.size)
            }
        }
    }

    /// Any size AppKit gives the editor, never narrower than `leastWidth`.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(NSSize(width: max(newSize.width, leastWidth), height: newSize.height))
    }

    /// Called after the input method changed the marked text, which AppKit does not report as a change of the text.
    var markedTextChanged: () -> Void = {}

    /// The input method's marked text: the field draws the tokens of the text it leaves, as after any edit.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        markedTextChanged()
    }

    /// The marked text is dropped or committed as is.
    override func unmarkText() {
        super.unmarkText()
        markedTextChanged()
    }

    /// Takes the window's own field editor's inset and sizes, so the field edits its text where the window's editor
    /// would; the padding is the field editors' 2 pt (`SearchTokenLook.padding`).
    func match(_ standard: NSTextView) {
        textContainerInset = standard.textContainerInset
        minSize = standard.minSize
        maxSize = standard.maxSize
    }

    /// Draws `tokens` over the text: their attributes as the layout's temporary attributes, everywhere but inside the
    /// input method's marked text, whose own underline AppKit keeps; their fills through the layout.
    func show(_ tokens: [SearchFieldToken]) {
        let layout = tokenLayout
        let length = tokenStorage.length
        let marked = hasMarkedText() ? markedRange() : NSRange(location: NSNotFound, length: 0)
        for piece in Self.pieces(of: NSRange(location: 0, length: length), outside: marked) {
            for key in SearchTokenLook.keys {
                layout.removeTemporaryAttribute(key, forCharacterRange: piece)
            }
        }
        let fitting = SearchFieldToken.fitting(tokens, length: length)
        for token in fitting {
            for piece in Self.pieces(of: token.range, outside: marked) {
                layout.addTemporaryAttributes(SearchTokenLook.attributes(of: token.kind), forCharacterRange: piece)
            }
        }
        layout.tokens = fitting
        layout.length = length
        layout.fill = FabricColor.color(.searchTokenFill)
        needsDisplay = true
    }

    /// `range` without the part `marked` covers: none, one or two pieces.
    static func pieces(of range: NSRange, outside marked: NSRange) -> [NSRange] {
        guard marked.location != NSNotFound, let overlap = range.intersection(marked), overlap.length > 0 else {
            return range.length > 0 ? [range] : []
        }
        let before = NSRange(location: range.location, length: overlap.location - range.location)
        let after = NSRange(location: NSMaxRange(overlap), length: NSMaxRange(range) - NSMaxRange(overlap))
        return [before, after].filter { $0.length > 0 }
    }
}

/// The token field's cell: the band field's cell, editing with the field's own editor, and while idle drawing the text
/// through the same layout the editor uses, so a token looks the same focused or not.
final class SearchTokenFieldCell: BandSearchFieldCell {
    /// The field, which holds the editor and the tokens.
    weak var tokenField: SearchTokenField?

    /// The editor of a click into the field, never narrower than the field's text area (`keepWide`).
    override func edit(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, event: NSEvent?) {
        super.edit(withFrame: rect, in: controlView, editor: textObj, delegate: delegate, event: event)
        keepWide(textObj, in: controlView)
    }

    /// The editor of focus moved into the field, never narrower than the field's text area (`keepWide`).
    override func select(withFrame rect: NSRect, in controlView: NSView, editor textObj: NSText, delegate: Any?, start selStart: Int, length selLength: Int) {
        super.select(withFrame: rect, in: controlView, editor: textObj, delegate: delegate, start: selStart, length: selLength)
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
    override func fieldEditor(for controlView: NSView) -> NSTextView? {
        guard let field = tokenField, controlView === field else {
            return super.fieldEditor(for: controlView)
        }
        if let window = FormKit.window(of: field), let standard = window.fieldEditor(true, for: nil) as? NSTextView, standard !== field.editor {
            field.editor.match(standard)
        }
        return field.editor
    }

    /// The text and its tokens through the token layout while the field is idle and holds a token; AppKit's own drawing
    /// otherwise, and always while the field is edited (the editor draws the text then).
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard let field = tokenField, field.currentEditor() == nil, !field.tokens.isEmpty, !stringValue.isEmpty else {
            super.drawInterior(withFrame: cellFrame, in: controlView)
            return
        }
        if let cancel = cancelButtonCell {
            cancel.draw(withFrame: cancelButtonRect(forBounds: cellFrame), in: controlView)
        }
        let idle = field.idleLayout(in: cellFrame)
        let glyphs = idle.layout.glyphRange(for: idle.container)
        idle.layout.drawBackground(forGlyphRange: glyphs, at: idle.origin)
        idle.layout.drawGlyphs(forGlyphRange: glyphs, at: idle.origin)
        withExtendedLifetime(idle.storage) {}
    }
}

/// The search field whose query's modifier clauses are drawn token-like (DESIGN.md 3.6.1, C63; Q9 to Q13): the band's
/// field, whose text is the query, character for character. A clause the parser names (`tokenizer`, the query
/// language's) keeps its place and stays text: the caret moves through it letter by letter, selection, copy, paste,
/// undo, the input method's marked text and dictation behave as in any text field, and VoiceOver reads the plain text.
/// Only the drawing changes, through the field editor's layout (`SearchTokenFieldEditor`) and, while idle, the same
/// layout in the cell. The field asks `tokenizer` again after every change of its text, so an undo or a paste redraws
/// the tokens of the text it leaves.
///
/// ```swift
/// let field = SearchTokenField()
/// field.tokenizer = { text in QueryLanguage.parse(text).clauses.map { SearchFieldToken(range: $0.range, kind: $0.kind) } }
/// field.stringValue = "budget from:@ava in:#design"     // two tokens drawn
/// ```
package final class SearchTokenField: BandSearchField {
    /// What the query's clauses are: the parser's answer for the text now. None by default.
    package var tokenizer: (String) -> [SearchFieldToken] = { _ in [] } {
        didSet { refreshTokens() }
    }
    /// The tokens drawn now, as `tokenizer` answered for the text now and `SearchFieldToken.fitting` kept.
    package private(set) var tokens: [SearchFieldToken] = []
    /// Pictures to draw in the visible query, supplied by the window that knows its named rooms.
    var queryBadges: (String) -> [Int: NSImage] = { _ in [:] }
    /// The field's own field editor.
    let editor = SearchTokenFieldEditor()

    /// An empty field.
    package convenience init() {
        let cell = SearchTokenFieldCell(textCell: "")
        self.init(cell: cell)
        cell.tokenField = self
        editor.markedTextChanged = { [weak self] in self?.refreshTokens() }
        editor.tokenLayout.charactersEdited = { [weak self] in self?.editorTextEdited() }
    }

    /// The editor's text changed by any path: it draws the tokens of the text it now holds, and while it edits the field
    /// those are the field's tokens. A value set while the field is edited reaches the editor without a text change the
    /// field hears of (AppKit ends and restarts the editing around it), and was drawn without its tokens.
    private func editorTextEdited() {
        let text = editor.tokenStorage.string
        let found = SearchFieldToken.fitting(tokenizer(text), length: (text as NSString).length)
        editor.show(found)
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
    override package var stringValue: String {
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
    override package func textDidChange(_ notification: Notification) {
        super.textDidChange(notification)
        refreshTokens()
    }

    /// The editing ended: the idle drawing takes over with the tokens of the text kept.
    override package func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        refreshTokens()
    }

    /// Focus came in: the editor draws the tokens of the text it was handed.
    override package func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        refreshTokens()
        return became
    }

    /// Asks `tokenizer` about the text now and draws its answer, in the editor while one edits the field.
    package func refreshTokens() {
        let text = currentText
        tokens = SearchFieldToken.fitting(tokenizer(text), length: (text as NSString).length)
        if currentEditor() === editor {
            editor.show(tokens)
            editor.tokenLayout.badges = queryBadges(text)
        }
        needsDisplay = true
    }

    /// Redraws the conversation images in both modes without editing the query or touching the selection.
    func refreshBadges() {
        if currentEditor() === editor {
            editor.tokenLayout.badges = queryBadges(currentText)
            editor.needsDisplay = true
        } else {
            editor.tokenLayout.badges = [:]
        }
        needsDisplay = true
    }

    /// The idle layout of the field's text in `cellFrame`: the editor's metrics, placed where the editor would sit, the
    /// tokens' attributes over the field's font and colour. Built for each drawing, from the plain text.
    func idleLayout(in cellFrame: NSRect) -> (storage: NSTextStorage, layout: SearchTokenLayoutManager, container: NSTextContainer, origin: CGPoint) {
        let text = stringValue
        let base: [NSAttributedString.Key: Any] = [.font: font ?? BandSearchField.font, .foregroundColor: textColor ?? NSColor.textColor]
        let storage = NSTextStorage(string: text, attributes: base)
        for token in tokens where NSMaxRange(token.range) <= storage.length {
            storage.addAttributes(SearchTokenLook.attributes(of: token.kind), range: token.range)
        }
        let layout = SearchTokenLayoutManager()
        layout.tokens = tokens
        layout.badges = queryBadges(text)
        layout.length = storage.length
        layout.fill = FabricColor.color(.searchTokenFill)
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = SearchTokenLook.padding
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let rect = (cell as? NSSearchFieldCell)?.searchTextRect(forBounds: cellFrame) ?? cellFrame
        let used = layout.usedRect(for: container)
        let inset = editor.textContainerInset
        let origin = CGPoint(x: rect.minX + inset.width, y: rect.minY + inset.height + max((rect.height - used.height) / 2 - inset.height, 0))
        return (storage, layout, container, origin)
    }

    /// Where each token's fill is drawn now, in the field's coordinates: the editor's while the field is edited, else the
    /// idle layout's (tests compare the two, and renders).
    package var tokenShapes: [CGRect] {
        if currentEditor() === editor {
            let origin = editor.textContainerOrigin
            return SearchTokenLook.shapes(of: tokens, in: editor.tokenLayout, length: editor.tokenStorage.length, at: origin).map {
                editor.convert($0, to: self)
            }
        }
        let idle = idleLayout(in: bounds)
        defer { withExtendedLifetime(idle.storage) {} }
        return SearchTokenLook.shapes(of: tokens, in: idle.layout, length: idle.storage.length, at: idle.origin)
    }
}
