public import AppKit

/// One summary under a search result. Only a reply count opens a thread.
package struct SearchResultPill: Equatable {
    /// The glyph before the words, drawn in the pill's ink; nil for an emoji pill.
    package let glyph: NSImage?
    /// The count, or the emoji.
    package let words: String
    package let reactionCount: Int64?
    package let replyTitle: String?

    /// A pill of `glyph` and `words`.
    package init(glyph: NSImage?, words: String, reactionCount: Int64? = nil, replyTitle: String? = nil) {
        self.glyph = glyph
        self.words = words
        self.reactionCount = reactionCount
        self.replyTitle = replyTitle
    }
}

/// The row of count pills under a search result's text (replies, reactions), as Slack's result card draws them.
@MainActor
package final class SearchResultPillsView: FlippedProgrammaticView {
    /// A pill's measures and type.
    package struct Look {
        /// The pill's fill, edge and ink.
        let fill: NSColor
        let edge: NSColor
        let ink: NSColor
        let link: NSColor
        /// The count's font and the emoji's font.
        let font: NSFont
        let emojiFont: NSFont

        /// A look of these colours and fonts.
        package init(fill: NSColor, edge: NSColor, ink: NSColor, link: NSColor, font: NSFont, emojiFont: NSFont) {
            self.fill = fill
            self.edge = edge
            self.ink = ink
            self.link = link
            self.font = font
            self.emojiFont = emojiFont
        }
    }

    /// The padding inside a pill's edge, the glyph's side, the glyph-to-count gap, the gap between pills and the emoji's
    /// box width.
    private let padding: CGFloat
    private let glyphSide: CGFloat
    private let glyphGap: CGFloat
    private let pillGap: CGFloat
    private let emojiWidth: CGFloat
    private let look: (NSAppearance) -> Look
    package var openReplies: () -> Void = {}
    private var replyButton: ActionButtonView?
    private var overReplies = false

    /// The pills drawn.
    package var pills: [SearchResultPill] = [] {
        didSet {
            if pills != oldValue {
                showReplyButton(pills.first?.replyTitle)
                invalidateIntrinsicContentSize()
                needsLayout = true
                needsDisplay = true
            }
        }
    }

    private func showReplyButton(_ title: String?) {
        guard let title else {
            replyButton?.removeFromSuperview()
            replyButton = nil
            overReplies = false
            return
        }
        if replyButton == nil {
            let button = ActionButtonView(frame: .zero)
            button.title = ""
            button.isBordered = false
            button.reach = .shared
            button.activatesFocusedReturn = true
            button.target = self
            button.action = #selector(repliesPressed)
            let hover = ControlHoverView(frame: .zero)
            hover.autoresizingMask = [.width, .height]
            hover.changed = { [weak self] inside, _ in
                self?.overReplies = inside
                self?.needsDisplay = true
            }
            button.addSubview(hover)
            addSubview(button)
            replyButton = button
        }
        replyButton?.toolTip = title
        replyButton?.setAccessibilityLabel(title)
        replyButton?.cell?.setAccessibilityLabel(title)
    }

    @objc private func repliesPressed() {
        if pills.first?.replyTitle != nil { openReplies() }
    }

    override package func layout() {
        super.layout()
        guard let replyButton, let frame = frames(in: look(effectiveAppearance)).first else { return }
        replyButton.isHidden = frame.maxX > bounds.maxX + 0.5 || bounds.isEmpty
        replyButton.frame = replyButton.isHidden ? .zero : frame
    }

    /// A row measured by these insets, in `look`.
    package init(
        padding: CGFloat, glyphSide: CGFloat, glyphGap: CGFloat, pillGap: CGFloat, emojiWidth: CGFloat, look: @escaping (NSAppearance) -> Look
    ) {
        self.padding = padding
        self.glyphSide = glyphSide
        self.glyphGap = glyphGap
        self.pillGap = pillGap
        self.emojiWidth = emojiWidth
        self.look = look
        super.init(frame: .zero)
        setAccessibilityElement(false)
    }

    /// The pills' frames along the row.
    private func frames(in look: Look) -> [CGRect] {
        var x: CGFloat = 0
        return pills.map { pill in
            let width = 2 * padding + contentWidth(of: pill, look: look)
            defer { x += width + pillGap }
            return CGRect(x: x, y: 0, width: ceil(width * 100) / 100, height: bounds.height)
        }
    }

    /// The width of a pill's glyph and words.
    private func contentWidth(of pill: SearchResultPill, look: Look) -> CGFloat {
        if let count = pill.reactionCount {
            return emojiWidth + glyphGap + (String(count) as NSString).size(withAttributes: [.font: look.font]).width
        }
        let words = (pill.words as NSString).size(withAttributes: [.font: look.font]).width
        return (pill.glyph == nil ? 0 : glyphSide + (pill.words.isEmpty ? 0 : glyphGap)) + words
    }

    /// The row's width.
    override public var intrinsicContentSize: NSSize {
        let look = look(effectiveAppearance)
        let widths = pills.map { 2 * padding + contentWidth(of: $0, look: look) }
        return NSSize(width: ceil(widths.reduce(0, +) + CGFloat(max(widths.count - 1, 0)) * pillGap), height: NSView.noIntrinsicMetric)
    }

    /// Draws each pill: its rounded plate and edge, its glyph and its words.
    override public func draw(_ dirtyRect: NSRect) {
        let look = look(effectiveAppearance)
        for (pill, frame) in zip(pills, frames(in: look)) {
            guard frame.maxX <= bounds.maxX + 0.5 else { break }
            let active = pill.replyTitle != nil
            let ink = active ? look.link : look.ink
            let plate = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: frame.height / 2 - 0.5, yRadius: frame.height / 2 - 0.5)
            (active && overReplies ? ink.withAlphaComponent(0.16) : look.fill).setFill()
            plate.fill()
            (active ? ink.withAlphaComponent(overReplies ? 1 : 0.55) : look.edge).setStroke()
            plate.lineWidth = 1
            plate.stroke()
            var x = frame.minX + padding
            if pill.reactionCount != nil {
                let size = (pill.words as NSString).size(withAttributes: [.font: look.emojiFont])
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: CGRect(x: x, y: frame.minY, width: emojiWidth, height: frame.height)).addClip()
                (pill.words as NSString).draw(
                    at: CGPoint(x: x + (emojiWidth - size.width) / 2, y: frame.midY - size.height / 2), withAttributes: [.font: look.emojiFont])
                NSGraphicsContext.restoreGraphicsState()
                x += emojiWidth + glyphGap
            }
            if let glyph = pill.glyph {
                let tinted = NSImage(size: glyph.size, flipped: false) { rect in
                    glyph.draw(in: rect)
                    ink.set()
                    rect.fill(using: .sourceAtop)
                    return true
                }
                tinted.draw(in: CGRect(x: x, y: frame.midY - glyphSide / 2, width: glyphSide, height: glyphSide))
                x += glyphSide + glyphGap
            }
            let font = look.font
            let baseline = frame.midY + (font.ascender + font.descender) / 2
            let words = pill.reactionCount.map(String.init) ?? pill.words
            (words as NSString).draw(at: CGPoint(x: x, y: baseline - font.ascender), withAttributes: [.font: font, .foregroundColor: ink])
        }
    }

    /// Reactions and attachments remain read-only summaries.
    override public func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point), let replyButton, !replyButton.isHidden else { return nil }
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        return replyButton.frame.contains(local) ? replyButton : nil
    }

    /// Colours follow the appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
