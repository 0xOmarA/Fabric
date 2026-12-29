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
/// the clause's glyphs. An unresolved clause keeps the same readable ink and fill, with a dotted underline and border.
@MainActor
package enum SearchTokenLook {
    /// The fill's corner radius.
    nonisolated package static let radius = ToolbarSearchMetrics.tokenRadius
    /// How far the fill reaches past the clause's glyphs on each side, as Slack's chip does (`search/016`): drawn outside
    /// the glyph bounds, so no glyph and no caret position moves.
    nonisolated package static let sidePadding = ToolbarSearchMetrics.tokenPadding
    /// The text container's line fragment padding, the field editor's and the idle layout's alike.
    nonisolated package static let padding = ToolbarSearchMetrics.textPadding

    /// The attributes drawn over a token of `kind`, as temporary attributes of the field editor's layout or attributes
    /// of the idle layout: never written into the field's text.
    static func attributes(of kind: SearchFieldTokenKind, ink: NSColor, unresolvedInk: NSColor) -> [NSAttributedString.Key: Any] {
        switch kind {
        case .person, .conversation, .date, .other:
            [.foregroundColor: ink]
        case .notFound:
            [
                .foregroundColor: ink, .underlineStyle: NSUnderlineStyle([.single, .patternDot]).rawValue,
                .underlineColor: unresolvedInk,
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
            guard token.range.length > 0, NSMaxRange(token.range) <= length else {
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
nonisolated package final class SearchTokenLayoutManager: NSLayoutManager {
    /// The tokens of the text laid out.
    var tokens: [SearchFieldToken] = []
    /// The tokens' fill, `searchTokenFill`, set by the field.
    var fill: NSColor = .clear
    /// The unresolved clause border and dotted underline use the readable chip ink.
    var unresolvedInk: NSColor = .clear
    /// The length of the text laid out, set by the field with the tokens.
    var length = 0
    /// The symbols and avatar pictures in the displayed query, keyed by their character slot.
    package var badges: [Int: NSImage] = [:]
    /// Called after the layout took an edit of its text's characters, by any path: typing, an undo, or the field's value
    /// set while it is edited, which AppKit hands the editor without a text change the field hears of. The field draws
    /// the tokens of the text the editor now holds (`BandSearchField.editorTextEdited`).
    var charactersEdited: @MainActor @Sendable () -> Void = {}

    /// Takes an edit of the text, then reports a change of its characters: the temporary attributes of the edited range
    /// are AppKit's to drop here, so the tokens are drawn again after it, not before.
    override package func processEditing(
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
    override package func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        fill.setFill()
        for token in tokens {
            guard let shape = SearchTokenLook.shapes(of: [token], in: self, length: length, at: origin).first else { continue }
            let plate = NSBezierPath(roundedRect: shape, xRadius: SearchTokenLook.radius, yRadius: SearchTokenLook.radius)
            plate.fill()
            if token.kind == .notFound {
                unresolvedInk.setStroke()
                plate.lineWidth = 1
                plate.stroke()
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }

    /// Places the search scope's lock or avatar in the inline space reserved for it.
    override package func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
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
package final class SearchTokenFieldEditor: NSTextView {
    /// A field can keep its editing groups separate from the rest of the window.
    package var editingHistory: UndoManager?
    /// Uses the query’s undo history while the shared field editor belongs to it.
    override package var undoManager: UndoManager? { editingHistory ?? super.undoManager }

    // A field editor normally forwards these menu actions to the window. The switcher has its
    // own history so neither previous searches nor the draft behind the field are edited here.
    /// Reverses the last query edit, including a completed suggestion.
    @objc(undo:) private func undoQuery(_ sender: Any?) {
        if !hasMarkedText() { undoManager?.undo() }
    }

    /// Restores an undone change to the current query.
    @objc(redo:) private func redoQuery(_ sender: Any?) {
        if !hasMarkedText() { undoManager?.redo() }
    }

    /// Enables editing menu items according to the active query’s history.
    override package func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(undoQuery(_:)): !hasMarkedText() && undoManager?.canUndo == true
        case #selector(redoQuery(_:)): !hasMarkedText() && undoManager?.canRedo == true
        default: super.validateMenuItem(menuItem)
        }
    }

    /// The layout that draws the tokens.
    package let tokenLayout: SearchTokenLayoutManager
    /// The editor's text, held here: the text view's own references to it are unowned.
    package let tokenStorage: NSTextStorage
    /// The editor's text container, held here.
    package let tokenContainer: NSTextContainer

    /// An editor over a TextKit 1 layout of its own.
    package init() {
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
    package required init?(coder: NSCoder) {
        nil
    }

    /// The least width the editor takes, the field's text area (`SearchTokenFieldCell.keepWide`): it grows with its text,
    /// and AppKit sizes it to its text again after each change of it and of the field's value.
    var leastWidth: CGFloat = 0 {
        didSet {
            if leastWidth != oldValue { fitLead() }
            if frame.width < leastWidth {
                setFrameSize(frame.size)
            }
        }
    }

    /// Any size AppKit gives the editor, never narrower than `leastWidth`.
    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(NSSize(width: max(newSize.width, leastWidth), height: newSize.height))
    }

    /// Drawn after the text while the caret ends it and no marked text is pending; nil for none.
    var completion: NSAttributedString? {
        didSet {
            if completion != oldValue { needsDisplay = true }
        }
    }

    /// Drawn before the text, which starts after it; nil for none.
    var lead: NSAttributedString? {
        didSet {
            if lead != oldValue { fitLead() }
            needsDisplay = true
        }
    }

    /// The results prefix is decoration outside the text storage. Leave it out when it would
    /// put the end of the query past the farthest position the field editor can scroll to.
    private func fitLead() {
        let wanted = lead?.size().width ?? 0
        let space = leastWidth - 2 * (textContainerInset.width + tokenContainer.lineFragmentPadding)
        let width = wanted > 0 && wanted + tokenStorage.size().width <= space ? wanted : 0
        guard width != leadWidth else { return }
        leadWidth = width
        invalidateTextContainerOrigin()
        needsDisplay = true
    }

    /// The text starts after the lead.
    override package var textContainerOrigin: NSPoint {
        let origin = super.textContainerOrigin
        return NSPoint(x: origin.x + leadWidth, y: origin.y)
    }

    private var leadWidth: CGFloat = 0

    /// After Return the switcher can still own a few keystrokes intended for
    /// the destination. Keep AppKit editing them in order, including corrections,
    /// but end the displayed query where the user submitted it.
    package var submittedLength: Int? {
        didSet {
            guard oldValue != submittedLength else { return }
            insertionPointColor = submittedLength == nil ? .textInsertionPointColor : .clear
            needsDisplay = true
        }
    }

    /// Where the lead's top-left corner is drawn, in the editor's coordinates; nil while there is no lead or text.
    package var leadOrigin: NSPoint? {
        guard leadWidth > 0, let shown = lead, tokenStorage.length > 0 else { return nil }
        let line = unsafe tokenLayout.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
        let baseline = super.textContainerOrigin.y + line.minY + tokenLayout.location(forGlyphAt: 0).y
        let ascender = (unsafe shown.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.ascender ?? 0
        return NSPoint(x: super.textContainerOrigin.x + tokenContainer.lineFragmentPadding, y: baseline - ascender)
    }

    /// The text, then the completion after its last character.
    override package func draw(_ dirtyRect: NSRect) {
        if let submittedLength, tokenStorage.length > submittedLength, !hasMarkedText() {
            let query = NSRange(location: 0, length: submittedLength)
            let glyphs = unsafe tokenLayout.glyphRange(forCharacterRange: query, actualCharacterRange: nil)
            tokenLayout.drawGlyphs(forGlyphRange: glyphs, at: textContainerOrigin)
            return
        }
        super.draw(dirtyRect)
        let length = tokenStorage.length
        guard let completion, length > 0, !hasMarkedText(), selectedRange() == NSRange(location: length, length: 0) else {
            return
        }
        let glyphs = unsafe tokenLayout.glyphRange(forCharacterRange: NSRange(location: length - 1, length: 1), actualCharacterRange: nil)
        let last = tokenLayout.boundingRect(forGlyphRange: glyphs, in: tokenContainer)
        let line = unsafe tokenLayout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let origin = textContainerOrigin
        // On the text's own baseline: the line can be taller than the completion's font alone makes it.
        let baseline = origin.y + line.minY + tokenLayout.location(forGlyphAt: glyphs.location).y
        let ascender = (unsafe completion.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.ascender ?? 0
        completion.draw(at: NSPoint(x: origin.x + last.maxX, y: baseline - ascender))
    }

    /// The caret moved: the completion shows only while the caret ends the text.
    override package func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if completion != nil { needsDisplay = true }
    }

    /// Called after the input method changed the marked text, which AppKit does not report as a change of the text.
    var markedTextChanged: () -> Void = {}

    /// The input method's marked text: the field draws the tokens of the text it leaves, as after any edit.
    override package func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        markedTextChanged()
    }

    /// The marked text is dropped or committed as is.
    override package func unmarkText() {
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
    func show(_ tokens: [SearchFieldToken], fill: NSColor, ink: NSColor, unresolvedInk: NSColor) {
        if lead != nil { fitLead() }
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
                layout.addTemporaryAttributes(SearchTokenLook.attributes(of: token.kind, ink: ink, unresolvedInk: unresolvedInk), forCharacterRange: piece)
            }
        }
        layout.tokens = fitting
        layout.length = length
        layout.fill = fill
        layout.unresolvedInk = unresolvedInk
        needsDisplay = true
    }

    /// `range` without the part `marked` covers: none, one or two pieces.
    package static func pieces(of range: NSRange, outside marked: NSRange) -> [NSRange] {
        guard marked.location != NSNotFound, let overlap = range.intersection(marked), overlap.length > 0 else {
            return range.length > 0 ? [range] : []
        }
        let before = NSRange(location: range.location, length: overlap.location - range.location)
        let after = NSRange(location: NSMaxRange(overlap), length: NSMaxRange(range) - NSMaxRange(overlap))
        return [before, after].filter { $0.length > 0 }
    }
}
