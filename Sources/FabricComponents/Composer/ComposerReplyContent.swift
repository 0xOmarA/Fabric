package import AppKit

/// C56 reply context. The app provides the translated title, a plain excerpt, and any already available media pixels.
package final class ComposerReplyContent: NSView {
    /// The reply or thread icon.
    private let glyph = NSImageView()
    /// The formatted reply heading.
    private let title = NSTextField(labelWithString: "")
    /// The message excerpt or media kind.
    private let quote = NSTextField(labelWithString: "")
    /// A square crop of the original's loaded image or video poster.
    package let thumbnail = NSView()
    /// The native cancel button supplied by the host.
    private let close: NSButton

    /// Creates the shared reply content with the app's quote style and cancel control.
    package init(close: NSButton, quoteFont: NSFont, quoteInk: NSColor, glyphInk: NSColor) {
        self.close = close
        super.init(frame: .zero)
        glyph.contentTintColor = glyphInk
        title.lineBreakMode = .byTruncatingTail
        quote.font = quoteFont
        quote.textColor = quoteInk
        quote.lineBreakMode = .byTruncatingTail
        quote.maximumNumberOfLines = 1
        thumbnail.wantsLayer = true
        thumbnail.layer?.contentsGravity = .resizeAspectFill
        thumbnail.layer?.cornerRadius = ComposerReplyMetrics.thumbnailRadius
        thumbnail.layer?.masksToBounds = true
        thumbnail.isHidden = true
        for view in [glyph, title, quote, thumbnail, close] as [NSView] {
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    /// The context row is composed in code.
    package required init?(coder: NSCoder) { nil }

    /// The content uses the upper-left origin of the surrounding band.
    override package var isFlipped: Bool { true }

    /// Replaces the reply facts together so the visible quote and its accessible name agree.
    package func show(glyph: NSImage?, title: NSAttributedString, quote: String, thumbnail: CGImage?) {
        self.glyph.image = glyph
        self.title.attributedStringValue = title
        self.quote.stringValue = quote
        self.thumbnail.layer?.contents = thumbnail
        self.thumbnail.isHidden = thumbnail == nil
        setAccessibilityLabel([title.string, quote].filter { !$0.isEmpty }.joined(separator: ": "))
        needsLayout = true
    }

    /// The labels and picture let clicks through to the editor's background. Cancel owns its native hit rectangle.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === close ? hit : nil
    }

    /// Keeps the 28 pt preview within the existing band, with the kind beside it.
    override package func layout() {
        super.layout()
        let inner = bounds.height - ComposerFieldMetrics.edge
        let gap = ComposerReplyMetrics.gap
        let iconSide = ComposerReplyMetrics.iconSide
        let closeSide = ComposerReplyMetrics.closeSide
        let photoSide = ComposerReplyMetrics.thumbnailSide
        let lineHeight = ComposerReplyMetrics.lineHeight
        let midpoint = inner / 2
        glyph.frame = CGRect(x: ComposerFieldMetrics.textInset, y: midpoint - iconSide / 2, width: iconSide, height: iconSide)
        close.frame = CGRect(x: bounds.width - gap - closeSide, y: midpoint - closeSide / 2, width: closeSide, height: closeSide)
        let photoLeading = glyph.frame.maxX + gap
        thumbnail.frame = CGRect(x: photoLeading, y: midpoint - photoSide / 2, width: photoSide, height: photoSide)
        let leading = thumbnail.isHidden ? photoLeading : thumbnail.frame.maxX + gap
        let width = max(close.frame.minX - gap - leading, 0)
        let hasTitle = !title.stringValue.isEmpty
        title.isHidden = !hasTitle
        title.frame = CGRect(x: leading, y: (midpoint - lineHeight).rounded(), width: width, height: lineHeight)
        let quoteY = hasTitle ? midpoint.rounded() : (midpoint - lineHeight / 2).rounded()
        quote.frame = CGRect(x: leading, y: quoteY, width: width, height: lineHeight)
        if userInterfaceLayoutDirection == .rightToLeft {
            for view in [glyph, close, thumbnail, title, quote] as [NSView] {
                view.frame.origin.x = bounds.width - view.frame.maxX
            }
        }
    }
}
