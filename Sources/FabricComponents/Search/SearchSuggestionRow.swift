public import AppKit

/// Geometry for a standard suggestion and a message preview, as Slack's search popover measures them.
private enum SuggestionRowMetrics {
    /// Quick suggestion tile corners.
    static let tileRadius: CGFloat = 5
    /// The leading symbol's box's inset.
    static let leadInset: CGFloat = 18
    /// The message preview portrait size.
    static let messagePortraitSide: CGFloat = 36
    /// Space before the message portrait.
    static let messagePortraitInset: CGFloat = 32
    /// Leading edge of the message text's labels, which keep their padding before the words.
    static let messageTextInset: CGFloat = 78
    /// Top of the message's line.
    static let messageBodyTop: CGFloat = 6
    /// Top of the name and time line.
    static let messageMetaTop: CGFloat = 28
    /// The space round the bullet between the name and the time.
    static let bulletGap: CGFloat = 6
    /// Title line height.
    static let titleHeight: CGFloat = 20
    /// A message's line height.
    static let bodyHeight: CGFloat = 18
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

/// One selectable row of the new panel: a symbol, an avatar or a glyph on a tile, the words, and what trails them (a
/// clause, a user ID, or the selected recent search's `xmark`); a message row has a larger avatar, one line of body with
/// its matches marked, and the sender's name, a bullet and the time under it, as Slack's quick messages do.
open class SearchSuggestionRow: NSView {
    /// The portrait side in a message preview.
    package static let messagePortraitSide = SuggestionRowMetrics.messagePortraitSide
    /// The leading symbol or portrait side in a standard suggestion.
    package static let leadingSide = SuggestionRowMetrics.leadSide
    /// A standalone glyph's side.
    package static let glyphSide = SuggestionRowMetrics.leadSide - 2 * SuggestionRowMetrics.glyphInset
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
    /// A message's time.
    private var timestamp = ""
    /// A message's conversation, after its time.
    private var context = ""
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

    /// Builds a standard suggestion or a message preview with a supplied portrait.
    package init(
        message: Bool, portrait: NSView, removeImage: NSImage?, removeTitle: String,
        titleFont: NSFont, subtitleFont: NSFont, timeFont: NSFont, bodyFont: NSFont, keycap: EnterKeycapView? = nil,
        palette: @escaping @MainActor () -> SearchSuggestionPalette
    ) {
        isMessage = message
        self.keycap = keycap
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
        for view in [tile, avatar, glyph, words, trailing, time, body, remove] as [NSView] {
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
        trailing.stringValue = isMessage ? "" : subtitle
        context = isMessage ? subtitle : ""
        self.timestamp = timestamp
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
        remove.isHidden = !(selected && !showsKeycap && removable)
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
        let right = bounds.maxX - SearchPanelMetrics.rowInset
        if isMessage {
            let side = metrics.messagePortraitSide
            avatar.frame = CGRect(x: metrics.messagePortraitInset, y: (bounds.height - side) / 2, width: side, height: side)
            let x = metrics.messageTextInset
            body.frame = CGRect(x: x, y: metrics.messageBodyTop, width: max(right - x, 0), height: metrics.bodyHeight)
            let nameWidth = min(ceil(words.fittingSize.width), max(right - x, 0) / 2)
            words.frame = CGRect(x: x, y: metrics.messageMetaTop, width: nameWidth, height: metrics.secondaryHeight)
            let timeX = words.frame.maxX + metrics.bulletGap
            time.frame = CGRect(x: timeX, y: metrics.messageMetaTop, width: max(right - timeX, 0), height: metrics.secondaryHeight)
            return
        }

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
        trailing.frame = CGRect(x: trailingX, y: centre - metrics.secondaryHeight / 2, width: max(end - trailingX, 0), height: metrics.secondaryHeight)
    }

    /// The time after the bullet, and the conversation after another, in `ink`.
    private func timeLine(_ ink: NSColor) -> NSAttributedString {
        let font = time.font ?? NSFont.systemFont(ofSize: 13)
        let gap = SuggestionRowMetrics.bulletGap
        let line = NSMutableAttributedString()
        for part in [timestamp, context] where !part.isEmpty {
            line.append(NSAttributedString(string: "•", attributes: [.font: font, .foregroundColor: ink, .kern: gap]))
            line.append(NSAttributedString(string: part, attributes: [.font: font, .foregroundColor: ink]))
            line.append(NSAttributedString(string: " ", attributes: [.font: font, .kern: gap - (" " as NSString).size(withAttributes: [.font: font]).width]))
        }
        return line
    }

    /// The selected fill and the inks: the selection is Slack's fill with every word in its ink.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let colors = palette()
            let selected = self.selected && !soft
            layer?.backgroundColor = self.selected ? (soft ? colors.soft : colors.selection).cgColor : CGColor.clear
            keycap?.colours = (colors.keycap, colors.body, colors.keycapEdge)
            tile.layer?.backgroundColor = colors.tile.cgColor
            let ink = selected ? colors.selectedInk : colors.body
            let meta = selected ? colors.selectedInk : colors.meta
            glyph.contentTintColor = ink
            remove.contentTintColor = ink
            remove.hoverFill = colors.selectedInk.withAlphaComponent(SuggestionRowMetrics.removeHoverOpacity)
            if isMessage {
                words.attributedStringValue = Self.inked(text, selected ? colors.selectedInk : colors.name, selected: selected)
                body.attributedStringValue = Self.inked(bodyText, ink, match: colors.match, selected: selected)
                time.attributedStringValue = timeLine(meta)
            } else {
                words.attributedStringValue = Self.inked(text, ink, selected: selected)
                body.attributedStringValue = Self.inked(bodyText, ink, selected: selected)
                time.textColor = meta
            }
            trailing.textColor = meta
        }
    }

    /// `text` in `ink`, its marks' fill kept unless selected (the selected bar is white on blue), as today's rows draw it.
    package static func inked(_ text: NSAttributedString, _ ink: NSColor, match: NSColor? = nil, selected: Bool) -> NSAttributedString {
        let shown = NSMutableAttributedString(attributedString: text)
        let whole = NSRange(location: 0, length: shown.length)
        shown.addAttribute(.foregroundColor, value: ink, range: whole)
        if selected {
            shown.removeAttribute(.backgroundColor, range: whole)
        } else if let match {
            var index = 0
            while index < whole.length {
                var range = NSRange()
                let fill = unsafe text.attribute(.backgroundColor, at: index, longestEffectiveRange: &range, in: whole)
                if fill != nil { shown.addAttribute(.foregroundColor, value: match, range: range) }
                index = max(NSMaxRange(range), index + 1)
            }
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
