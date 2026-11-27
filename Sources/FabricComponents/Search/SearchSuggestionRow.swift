public import AppKit

/// Geometry for a standard suggestion and a message preview (DESIGN §3.6.8.2).
private enum SuggestionRowMetrics {
    /// The message preview border.
    static let line: CGFloat = 1
    /// Quick suggestion tile corners.
    static let tileRadius: CGFloat = 5
    /// Message preview corners.
    static let cardRadius: CGFloat = 8
    /// Search suggestion leading and trailing inset.
    static let cardInset: CGFloat = 12
    /// Space above and below a message card.
    static let cardGap: CGFloat = 3
    /// The message preview portrait size.
    static let messagePortraitSide: CGFloat = 32
    /// Space before the message portrait.
    static let messagePortraitInset: CGFloat = 10
    /// Leading edge of the message text within the card.
    static let messageTextInset: CGFloat = 52
    /// Top of the time field within the card.
    static let messageTimeTop: CGFloat = 10
    /// Top of the name inside the card.
    static let messageNameTop: CGFloat = 9
    /// Top of the context inside the card.
    static let messageContextTop: CGFloat = 11
    /// Top of the excerpt inside the card.
    static let messageBodyTop: CGFloat = 31
    /// Title and excerpt line height.
    static let titleHeight: CGFloat = 18
    /// Subtitle and timestamp line height.
    static let secondaryHeight: CGFloat = 16
    /// Standard suggestion icon or portrait side.
    static let leadSide: CGFloat = 20
    /// Glyph inset on a tile.
    static let tileGlyphInset: CGFloat = 3
    /// Inset of a standalone glyph.
    static let glyphInset: CGFloat = 1
    /// Gap after the leading symbol.
    static let titleGap: CGFloat = 10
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

/// One selectable row of the new panel: a symbol, a 20 pt avatar or a glyph on a 20 pt tile, the words, and what trails
/// them (a clause, a user ID, a time, or the selected recent search's `xmark`); a message row is 66 pt with a 32 pt
/// avatar, the name in Bold, the context and time in `metaText`, and one line of body with its matches marked.
open class SearchSuggestionRow: NSView {
    /// The portrait side in a message preview.
    package static let messagePortraitSide = SuggestionRowMetrics.messagePortraitSide
    /// The leading symbol or portrait side in a standard suggestion.
    package static let leadingSide = SuggestionRowMetrics.leadSide
    /// The layout and selection treatment of a message preview.
    private let isMessage: Bool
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
    /// A message's card: Slack's bordered, rounded rectangle around each recent message (`search/008`).
    package let card = NSView()
    /// The words.
    package let words: NSTextField
    /// What trails the words: a clause, a user ID, a context.
    package let trailing: NSTextField
    /// A message's time.
    private let time: NSTextField
    /// A message's line of body.
    package let body: NSTextField
    /// The selected recent search's cross, which removes it.
    package let remove = SearchSuggestionRemoveButton()
    /// The words before colouring.
    private var text = NSAttributedString()
    /// The body before colouring.
    private var bodyText = NSAttributedString()
    /// Whether the glyph sits on a tile.
    private var tiled = false
    /// Whether the leading part is an avatar.
    private var showsAvatar = false
    /// Called when the row is clicked.
    package var pressed: () -> Void = {}
    /// Called when the cross is clicked.
    package var removePressed: () -> Void = {} {
        didSet {
            remove.pressed = removePressed
        }
    }
    /// Whether the row is selected.
    package var selected = false {
        didSet {
            remove.isHidden = !(selected && isRecentSearch)
            needsLayout = true
            refreshColours()
        }
    }

    /// Builds a standard suggestion or a message preview with a supplied portrait.
    package init(
        message: Bool, portrait: NSView, removeImage: NSImage?, removeTitle: String,
        titleFont: NSFont, subtitleFont: NSFont, timeFont: NSFont, bodyFont: NSFont,
        palette: @escaping @MainActor () -> SearchSuggestionPalette
    ) {
        isMessage = message
        avatar = portrait
        self.palette = palette
        words = suggestionLabel(titleFont)
        trailing = suggestionLabel(subtitleFont)
        time = suggestionLabel(timeFont)
        body = suggestionLabel(bodyFont)
        super.init(frame: CGRect(x: 0, y: 0, width: SearchPanelMetrics.minimumWidth, height: isMessage ? SearchPanelMetrics.messageRowHeight : SearchPanelMetrics.rowHeight))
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
        card.wantsLayer = true
        card.layer?.cornerRadius = SuggestionRowMetrics.cardRadius
        card.layer?.cornerCurve = .continuous
        card.layer?.borderWidth = SuggestionRowMetrics.line
        card.isHidden = !isMessage
        for view in [card, tile, avatar, glyph, words, trailing, time, body, remove] as [NSView] {
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
        refreshColours()
    }

    /// Rows are built in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Applies the current display facts, including the leading treatment and the spoken text.
    package func show(
        title: NSAttributedString, subtitle: String, timestamp: String, excerpt: NSAttributedString,
        symbol: NSImage?, tiled: Bool, showsPortrait: Bool, inlineSubtitle: Bool, removable: Bool,
        accessibilityKind: String, accessibilityTitle: String
    ) {
        text = title
        trailing.stringValue = subtitle
        time.stringValue = timestamp
        bodyText = excerpt
        glyph.image = symbol
        self.tiled = tiled
        showsAvatar = showsPortrait
        trailingInline = inlineSubtitle
        trailing.alignment = inlineSubtitle || isMessage ? .left : .right
        isRecentSearch = removable
        tile.isHidden = !tiled
        avatar.isHidden = !showsPortrait
        glyph.isHidden = showsPortrait
        remove.isHidden = !(selected && removable)
        setAccessibilityRoleDescription(accessibilityKind)
        setAccessibilityLabel(accessibilityTitle)
        refreshColours()
        needsLayout = true
    }

    /// Top-left coordinates.
    override public var isFlipped: Bool {
        true
    }

    /// Places the parts.
    override public func layout() {
        super.layout()
        let metrics = SuggestionRowMetrics.self
        if isMessage {
            let box = bounds.insetBy(dx: metrics.cardInset, dy: metrics.cardGap)
            card.frame = box
            let side = metrics.messagePortraitSide
            avatar.frame = CGRect(x: box.minX + metrics.messagePortraitInset, y: box.midY - side / 2, width: side, height: side)
            let x = box.minX + metrics.messageTextInset
            time.sizeToFit()
            let timeWidth = ceil(time.frame.width)
            let end = box.maxX - metrics.cardInset
            time.frame = CGRect(x: end - timeWidth, y: box.minY + metrics.messageTimeTop, width: timeWidth, height: metrics.secondaryHeight)
            words.sizeToFit()
            let nameWidth = min(ceil(words.frame.width), max(end - x - timeWidth - metrics.cardInset, 0) / 2)
            words.frame = CGRect(x: x, y: box.minY + metrics.messageNameTop, width: nameWidth, height: metrics.titleHeight)
            trailing.frame = CGRect(
                x: words.frame.maxX + metrics.textGap, y: box.minY + metrics.messageContextTop,
                width: max(time.frame.minX - words.frame.maxX - 2 * metrics.textGap, 0), height: metrics.secondaryHeight)
            body.frame = CGRect(x: x, y: box.minY + metrics.messageBodyTop, width: max(end - x, 0), height: metrics.titleHeight)
            return
        }

        let centre = bounds.midY
        let lead = CGRect(x: metrics.cardInset, y: centre - metrics.leadSide / 2, width: metrics.leadSide, height: metrics.leadSide)
        tile.frame = lead
        avatar.frame = lead
        let glyphInset = tiled ? metrics.tileGlyphInset : metrics.glyphInset
        glyph.frame = lead.insetBy(dx: glyphInset, dy: glyphInset)
        let x = lead.maxX + metrics.titleGap
        let right = bounds.maxX - metrics.cardInset
        let removeSide = metrics.removeSide
        let target = SuggestionRowMetrics.removeTarget
        let mark = CGRect(x: right - removeSide, y: centre - removeSide / 2, width: removeSide, height: removeSide)
        remove.frame = CGRect(x: mark.midX - target / 2, y: mark.midY - target / 2, width: target, height: target)
        trailing.sizeToFit()
        let trailingWidth = min(ceil(trailing.frame.width), bounds.width / 3)
        let end = remove.isHidden ? right : mark.minX - metrics.textGap
        words.sizeToFit()
        let reserved = trailingWidth > 0 ? trailingWidth + metrics.textGap : 0
        let wordsWidth = min(ceil(words.frame.width), max(end - x - reserved, 0))
        words.frame = CGRect(x: x, y: centre - metrics.titleHeight / 2, width: wordsWidth, height: metrics.titleHeight)
        let trailingX = trailingInline ? words.frame.maxX + metrics.textGap : end - trailingWidth
        trailing.frame = CGRect(x: trailingX, y: centre - metrics.secondaryHeight / 2, width: max(end - trailingX, 0), height: metrics.secondaryHeight)
    }

    /// The selected bar and the inks; a message's card shows its selection as a `tileFill` card in the usual inks, as
    /// Slack's cards do under the pointer.
    private func refreshColours() {
        if isMessage {
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let colors = palette()
                layer?.backgroundColor = CGColor.clear
                card.layer?.borderColor = colors.edge.cgColor
                card.layer?.backgroundColor = selected ? colors.tile.cgColor : CGColor.clear
                words.attributedStringValue = Self.inked(text, colors.name, selected: false)
                body.attributedStringValue = Self.inked(bodyText, colors.body, selected: false)
                trailing.textColor = colors.meta
                time.textColor = colors.meta
            }
            return
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let colors = palette()
            layer?.backgroundColor = selected ? colors.selection.cgColor : CGColor.clear
            tile.layer?.backgroundColor = colors.tile.cgColor
            let ink = selected ? colors.selectedInk : colors.body
            let meta = selected ? colors.selectedInk : colors.meta
            glyph.contentTintColor = ink
            remove.contentTintColor = ink
            remove.hoverFill = colors.selectedInk.withAlphaComponent(SuggestionRowMetrics.removeHoverOpacity)
            words.attributedStringValue = Self.inked(text, ink, selected: selected)
            body.attributedStringValue = Self.inked(bodyText, ink, selected: selected)
            trailing.textColor = meta
            time.textColor = meta
        }
    }

    /// `text` in `ink`, its marks' fill kept unless selected (the selected bar is white on blue), as today's rows draw it.
    package static func inked(_ text: NSAttributedString, _ ink: NSColor, selected: Bool) -> NSAttributedString {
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
        return hit === remove && !remove.isHidden ? remove : self
    }

    /// A click acts on the row; the cross takes its own presses (`hitTest(_:)`) and removes on their release.
    override public func mouseDown(with event: NSEvent) {
        pressed()
    }

    /// An Accessibility press acts on the row as a click does.
    override public func accessibilityPerformPress() -> Bool {
        pressed()
        return true
    }
}
