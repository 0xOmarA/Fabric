public import AppKit

/// Geometry of a search suggestion.
private enum SuggestionRowMetrics {
    /// Quick suggestion tile corners.
    static let tileRadius: CGFloat = 5
    /// The leading symbol's box's inset.
    static let leadInset: CGFloat = 18
    /// Title line height.
    static let titleHeight: CGFloat = 20
    /// Subtitle and timestamp line height.
    static let secondaryHeight: CGFloat = 16
    /// Standard suggestion icon or portrait side.
    static let leadSide: CGFloat = 20
    /// Glyph inset on a tile.
    static let tileGlyphInset: CGFloat = 3
    /// Inset of a standalone glyph.
    static let glyphInset: CGFloat = 1
    /// Gap after the leading symbol to the label, which keeps its padding before the words.
    static let titleGap: CGFloat = 12
    /// Side of the recent search removal mark.
    static let removeSide: CGFloat = 14
    /// Gap between text or control slots.
    static let textGap: CGFloat = 8
    /// The cross's round target around the remove symbol: the symbol's side and 4 pt on each side, all of it drawn
    /// while the pointer is over it (B-14).
    static let removeTarget: CGFloat = 22
    /// The cross's fill while the pointer is over its target: the selected row's ink at this opacity.
    static let removeHoverOpacity: CGFloat = 0.22
}

/// The suggestions panel stays open until the pointer is released over the
/// same choice. Dragging away or removing that choice cancels the press.
open class SearchSuggestionControl: FlippedProgrammaticView {
    package var pressed: () -> Void = {}
    private lazy var gesture = PressGesture(face: { [weak self] _ in self?.refreshColours() }) { [weak self] in self?.pressed() }

    package var held: Bool { gesture.isPressed }
    func refreshColours() { needsDisplay = true }

    func cancelPress() { gesture.cancel() }

    override public func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { cancelPress() }
        super.viewWillMove(toWindow: newWindow)
    }

    override public func mouseDown(with event: NSEvent) {
        gesture.mouseDown(event, in: self)
    }

    override public func mouseDragged(with event: NSEvent) {
        gesture.mouseDragged(event, in: self)
    }

    override public func mouseUp(with event: NSEvent) {
        let face = bounds.intersection(visibleRect)
        gesture.up(inside: !isHiddenOrHasHiddenAncestor && face.contains(convert(event.locationInWindow, from: nil)))
    }

    override public func accessibilityPerformPress() -> Bool {
        gesture.perform()
        return true
    }
}

/// One selectable row of the new panel: a symbol, an avatar or a glyph on a tile, the words, and what trails them (a
/// clause, a user ID, or the selected recent search's remove button).
open class SearchSuggestionRow: SearchSuggestionControl {
    /// The leading symbol or portrait side in a standard suggestion.
    package static let leadingSide = SuggestionRowMetrics.leadSide
    /// A standalone glyph's side.
    package static let glyphSide = SuggestionRowMetrics.leadSide - 2 * SuggestionRowMetrics.glyphInset
    /// The search roles for the current appearance.
    private let palette: @MainActor () -> SearchSuggestionPalette
    /// Whether the trailing subtitle is read next to the title.
    private var trailingInline = false
    /// Whether this row offers removal when selected.
    private var isRecentSearch = false
    /// The tile behind a glyph.
    private let tile = NSView()
    /// The glyph or symbol.
    private let glyph = SearchSuggestionGlyph()
    /// A person's or space's avatar.
    private let avatar: NSView
    /// The words.
    package let words: NSTextField
    /// What trails the words: a clause, a user ID, a context.
    package let trailing: NSTextField
    /// A secondary action follows the identity when the complete name and address fit.
    package var inlineAction: NSButton? {
        didSet {
            guard inlineAction !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let inlineAction { addSubview(inlineAction) }
            needsLayout = true
        }
    }
    /// The selected recent search's cross, which removes it.
    package let remove = SearchSuggestionRemoveButton()
    /// The words before colouring.
    private var text = NSAttributedString()
    /// Whether the glyph sits on a tile.
    private var tiled = false
    /// Whether the leading part is an avatar.
    private var showsAvatar = false
    private var standalone = false
    private var hovered = false

    /// On the full results page there is no enclosing suggestion list to
    /// handle pointer feedback. Its keyboard selection stays put on hover.
    package func useAsResult() {
        guard !standalone else { return }
        standalone = true
        soft = true
        layer?.cornerRadius = 6
        setAccessibilityRole(.button)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited], owner: self))
    }
    /// Called when the cross is clicked.
    package var removePressed: () -> Void = {} {
        didSet {
            remove.pressed = removePressed
        }
    }
    /// Whether the row is selected.
    package var selected = false {
        didSet {
            if selected != oldValue { selectionChanged() }
        }
    }
    /// Whether the selection is Slack's quiet one: a grey fill, the words as they rest, and the Enter keycap.
    package var soft = false {
        didSet {
            if soft != oldValue, selected { selectionChanged() }
        }
    }
    /// Whether the keyboard chose the row, so a soft selection shows Enter rather than the cross.
    package var keyed = true {
        didSet {
            if keyed != oldValue, selected, soft { selectionChanged() }
        }
    }
    /// The Enter keycap a keyed soft selection shows; none without one.
    private let keycap: EnterKeycapView?

    /// Whether the Enter keycap shows.
    package var showsEnterKeycap: Bool {
        keycap?.isHidden == false
    }

    /// Whether the selection shows Enter: a soft one the keyboard chose.
    private var showsKeycap: Bool {
        soft && keyed && keycap != nil
    }

    /// The cross, the keycap and the colours follow the selection.
    private func selectionChanged() {
        remove.isHidden = !(selected && !showsKeycap && isRecentSearch)
        keycap?.isHidden = !(selected && showsKeycap)
        needsLayout = true
        refreshColours()
    }

    package init(
        portrait: NSView, removeImage: NSImage?, removeTitle: String,
        titleFont: NSFont, subtitleFont: NSFont, keycap: EnterKeycapView? = nil,
        palette: @escaping @MainActor () -> SearchSuggestionPalette
    ) {
        self.keycap = keycap
        avatar = portrait
        self.palette = palette
        words = suggestionLabel(titleFont)
        trailing = suggestionLabel(subtitleFont)
        super.init(frame: CGRect(x: 0, y: 0, width: SearchPanelMetrics.minimumWidth, height: SearchPanelMetrics.rowHeight))
        wantsLayer = true
        tile.wantsLayer = true
        tile.layer?.cornerRadius = SuggestionRowMetrics.tileRadius
        remove.image = removeImage
        remove.isHidden = true
        remove.setAccessibilityElement(true)
        remove.setAccessibilityRole(.button)
        remove.cell?.setAccessibilityRole(.button)
        remove.setAccessibilityLabel(removeTitle)
        remove.cell?.setAccessibilityLabel(removeTitle)
        for view in [tile, avatar, glyph, words, trailing, remove] as [NSView] {
            addSubview(view)
        }
        if let keycap {
            keycap.isHidden = true
            addSubview(keycap)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
        refreshColours()
    }

    /// Applies the current display facts, including the leading treatment and the spoken text.
    package func show(
        title: NSAttributedString, subtitle: String,
        symbol: NSImage?, tiled: Bool, showsPortrait: Bool, inlineSubtitle: Bool, removable: Bool,
        accessibilityKind: String, accessibilityTitle: String
    ) {
        cancelPress()
        text = title
        trailing.stringValue = subtitle
        glyph.image = symbol
        self.tiled = tiled
        showsAvatar = showsPortrait
        trailingInline = inlineSubtitle
        trailing.alignment = inlineSubtitle ? .left : .right
        isRecentSearch = removable
        tile.isHidden = !tiled
        avatar.isHidden = !showsPortrait
        glyph.isHidden = showsPortrait
        remove.isHidden = !(selected && !showsKeycap && removable)
        setAccessibilityRoleDescription(accessibilityKind)
        setAccessibilityLabel(accessibilityTitle)
        refreshColours()
        needsLayout = true
    }

    /// Places the parts.
    override public func layout() {
        super.layout()
        let metrics = SuggestionRowMetrics.self
        let right = bounds.maxX - SearchPanelMetrics.rowInset
        let centre = bounds.midY
        let lead = CGRect(x: metrics.leadInset, y: centre - metrics.leadSide / 2, width: metrics.leadSide, height: metrics.leadSide)
        tile.frame = lead
        avatar.frame = lead
        let glyphInset = tiled ? metrics.tileGlyphInset : metrics.glyphInset
        glyph.frame = lead.insetBy(dx: glyphInset, dy: glyphInset)
        let x = lead.maxX + metrics.titleGap
        let removeSide = metrics.removeSide
        let target = SuggestionRowMetrics.removeTarget
        let mark = CGRect(x: right - removeSide, y: centre - removeSide / 2, width: removeSide, height: removeSide)
        remove.frame = CGRect(x: mark.midX - target / 2, y: mark.midY - target / 2, width: target, height: target)
        trailing.sizeToFit()
        let trailingWidth = min(ceil(trailing.frame.width), bounds.width / 3)
        var end = remove.isHidden ? right : mark.minX - metrics.textGap
        if let keycap, !keycap.isHidden {
            let width = keycap.width
            keycap.frame = CGRect(x: bounds.maxX - EnterKeycapView.trailing - width, y: (centre - keycap.height / 2).rounded(), width: width, height: keycap.height)
            end = keycap.frame.minX - metrics.textGap
        }
        words.sizeToFit()
        let reserved = trailingWidth > 0 ? trailingWidth + metrics.textGap : 0
        let wordsWidth = min(ceil(words.frame.width), max(end - x - reserved, 0))
        words.frame = CGRect(x: x, y: centre - metrics.titleHeight / 2, width: wordsWidth, height: metrics.titleHeight)
        let trailingX = trailingInline ? words.frame.maxX + metrics.textGap : end - trailingWidth
        var width = max(end - trailingX, 0)
        if let inlineAction {
            let size = ceil(inlineAction.intrinsicContentSize.width) + 12
            let subtitle = trailing.stringValue.isEmpty ? 0 : ceil(trailing.frame.width)
            let offset = subtitle > 0 ? subtitle + metrics.textGap : 0
            // Keep the target stationary when hovering hides the Enter keycap.
            let limit = keycap.map { bounds.maxX - EnterKeycapView.trailing - $0.width - metrics.textGap } ?? right
            inlineAction.isHidden = trailingX + offset + size > limit
            if !inlineAction.isHidden {
                width = subtitle
                inlineAction.frame = CGRect(x: trailingX + offset, y: centre - 15, width: size, height: 30)
            }
        }
        trailing.frame = CGRect(x: trailingX, y: centre - metrics.secondaryHeight / 2, width: width, height: metrics.secondaryHeight)
    }

    /// The selected fill and the inks: the selection is Slack's fill with every word in its ink.
    override func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let colors = palette()
            let selected = held || (self.selected && !soft)
            let fill: NSColor = selected ? colors.selection : self.selected || hovered ? colors.soft : .clear
            layer?.backgroundColor = fill.cgColor
            if standalone {
                layer?.borderColor = colors.selection.cgColor
                layer?.borderWidth = self.selected ? 1.5 : 0
            }
            keycap?.colours = (colors.keycap, colors.body, colors.keycapEdge)
            tile.layer?.backgroundColor = colors.tile.cgColor
            let ink = selected ? colors.selectedInk : colors.body
            let meta = selected ? colors.selectedInk : colors.meta
            glyph.contentTintColor = ink
            remove.contentTintColor = ink
            remove.hoverFill = colors.selectedInk.withAlphaComponent(SuggestionRowMetrics.removeHoverOpacity)
            words.attributedStringValue = Self.inked(text, ink, selected: selected)
            trailing.textColor = meta
        }
    }

    /// `text` in `ink`, its marks' fill kept unless selected (the selected bar is white on blue), as today's rows draw it.
    private static func inked(_ text: NSAttributedString, _ ink: NSColor, selected: Bool) -> NSAttributedString {
        let shown = NSMutableAttributedString(attributedString: text)
        let whole = NSRange(location: 0, length: shown.length)
        shown.addAttribute(.foregroundColor, value: ink, range: whole)
        if selected {
            shown.removeAttribute(.backgroundColor, range: whole)
        }
        return shown
    }

    /// Colours follow the appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// The parts are the row's, except the cross.
    override public func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else {
            return nil
        }
        if hit === inlineAction { return hit }
        return hit === remove && !remove.isHidden ? remove : self
    }

    override public func mouseEntered(with event: NSEvent) {
        guard standalone else { super.mouseEntered(with: event); return }
        hovered = true
        refreshColours()
    }

    override public func mouseExited(with event: NSEvent) {
        guard standalone else { super.mouseExited(with: event); return }
        hovered = false
        cancelPress()
        refreshColours()
    }
}
