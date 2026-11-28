package import AppKit

/// A link of a `SearchLinkTextView`: its characters and what it follows.
nonisolated package struct SearchTextLink: Sendable, Hashable {
    /// Its characters.
    package let range: NSRange
    /// What it follows.
    package let link: String

    /// A link over `range` following `link`.
    package init(range: NSRange, link: String) {
        self.range = range
        self.link = link
    }
}

/// Text of the results page whose only interactive parts are its links (a card's Show More, the coverage note's Show
/// Conversations and Try Again, a correction's links): a click elsewhere goes to the view under it. It owns its text
/// system and draws it, background marks included.
package final class SearchLinkTextView: NSView {
    /// Told the link pressed.
    package var followed: (String) -> Void = { _ in }
    /// The text.
    private let storage = NSTextStorage()
    /// Its layout.
    private let layoutManager = NSLayoutManager()
    /// Its container.
    private let container = NSTextContainer(size: CGSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
    /// The links and their ranges.
    package private(set) var links: [SearchTextLink] = []
    /// The link whose text received the current pointer press.
    private var pressedLink: SearchTextLink?

    /// A text.
    package init() {
        super.init(frame: .zero)
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
    }

    /// Texts are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `text`, whose links are `links`.
    package func show(_ text: NSAttributedString, links: [SearchTextLink]) {
        if !storage.isEqual(to: text) {
            storage.setAttributedString(text)
            pressedLink = nil
        }
        if self.links != links {
            pressedLink = nil
        }
        self.links = links
        needsDisplay = true
        discardCursorRects()
    }

    /// The text drawn.
    package var shown: NSAttributedString {
        NSAttributedString(attributedString: storage)
    }

    /// The height of the text laid out `width` wide.
    package func height(forWidth width: CGFloat) -> CGFloat {
        container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
        return ceil(layoutManager.usedRect(for: container).height)
    }

    /// Presses `link` as a click on it does (tests and VoiceOver's press).
    package func follow(_ link: String) {
        followed(link)
    }

    /// One action per link, named by its words, for VoiceOver and every Accessibility client: the text is one element,
    /// so without these its links (the coverage note's Show Conversations and Try Again, a closest match's names) could
    /// not be reached at all. AppKit reads the getter, so it is overridden.
    override package func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        let actions = links.compactMap(action(following:))
        return actions.isEmpty ? nil : actions
    }

    /// The Accessibility action that follows `link` as a click does, named by its words; nil for a link outside the text.
    private func action(following link: SearchTextLink) -> NSAccessibilityCustomAction? {
        guard let words = words(of: link) else {
            return nil
        }
        return NSAccessibilityCustomAction(name: words) { [weak self] in
            guard let self else {
                return false
            }
            followed(link.link)
            return true
        }
    }

    /// The characters of `link`, if it lies inside the text.
    private func words(of link: SearchTextLink) -> String? {
        guard link.range.length > 0, NSMaxRange(link.range) <= storage.length else {
            return nil
        }
        return (storage.string as NSString).substring(with: link.range)
    }

    /// The link at `point` in the view, if any.
    private func link(at point: CGPoint) -> SearchTextLink? {
        links.first { link in rects(of: link.range).contains { $0.contains(point) } }
    }

    /// The rectangles `range`'s characters are drawn in, one per line.
    package func rects(of range: NSRange) -> [CGRect] {
        guard range.length > 0, NSMaxRange(range) <= storage.length else {
            return []
        }
        container.size = CGSize(width: bounds.width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
        let first = layoutManager.glyphIndexForCharacter(at: range.location)
        let last = layoutManager.glyphIndexForCharacter(at: NSMaxRange(range) - 1)
        var rects: [CGRect] = []
        var glyph = first
        while glyph <= last {
            let start = glyph
            var end = glyph
            let lineTop = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).minY
            while end + 1 <= last, layoutManager.boundingRect(forGlyphRange: NSRange(location: end + 1, length: 1), in: container).minY == lineTop {
                end += 1
            }
            rects.append(layoutManager.boundingRect(forGlyphRange: NSRange(location: start, length: end - start + 1), in: container))
            glyph = end + 1
        }
        return rects
    }

    /// Draws the text with its background marks.
    override package func draw(_ dirtyRect: NSRect) {
        container.size = CGSize(width: bounds.width, height: .greatestFiniteMagnitude)
        let glyphs = layoutManager.glyphRange(for: container)
        layoutManager.drawBackground(forGlyphRange: glyphs, at: .zero)
        layoutManager.drawGlyphs(forGlyphRange: glyphs, at: .zero)
    }

    /// Only a link takes a click; anywhere else the click reaches the view under the text. The point is in the
    /// superview's coordinates, and every view of the page is flipped, so the frame's origin takes it to this view's.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        return link(at: local) == nil ? nil : self
    }

    /// Remembers a press without opening the link.
    override package func mouseDown(with event: NSEvent) {
        beginPress(at: convert(event.locationInWindow, from: nil))
    }

    /// Opens the link only if the pointer releases on the same target.
    override package func mouseUp(with event: NSEvent) {
        endPress(at: convert(event.locationInWindow, from: nil))
    }

    /// Finds the press target in the current laid-out text.
    package func beginPress(at point: CGPoint) {
        pressedLink = link(at: point)
    }

    /// Completes a click or cancels when the pointer has left the link.
    package func endPress(at point: CGPoint) {
        let pressed = pressedLink
        pressedLink = nil
        if let pressed, bounds.contains(point), link(at: point) == pressed {
            followed(pressed.link)
        }
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The pointing hand over the links.
    override package func resetCursorRects() {
        for link in links {
            for rect in rects(of: link.range) {
                addCursorRect(rect, cursor: .pointingHand)
            }
        }
    }

    /// The click that only brings Fabric forward does nothing.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }
}
