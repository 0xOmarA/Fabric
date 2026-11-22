package import AppKit

/// Measures and opens a small read-only utility window.
@MainActor
package enum ReferenceWindow {
    /// The Help window's initial content size.
    package static let helpSize = CGSize(width: 480, height: 560)

    /// The event source viewer's initial content size.
    package static let sourceSize = CGSize(width: 560, height: 480)

    /// Builds a native window with an independently resizable reading surface.
    package static func make(title: String, content: NSView, size: CGSize, resizable: Bool = true) -> NSWindow {
        var style: NSWindow.StyleMask = [.titled, .closable]
        if resizable { style.insert(.resizable) }
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: style, backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        if !resizable { window.titlebarSeparatorStyle = .none }
        window.contentView = content
        return window
    }
}

/// The fitted icon and selectable bundle identity in the About window.
package final class AboutIdentityView: NSView {
    /// The standard identity panel's compact geometry.
    nonisolated private enum Metrics {
        /// The width of the native content area.
        static let width: CGFloat = 284
        /// The icon's square before transparent padding in the asset.
        static let iconSide: CGFloat = 64
        /// Space at either side of a wrapped label.
        static let side: CGFloat = 20
        /// Space above the icon.
        static let top: CGFloat = 20
        /// Space after the last line.
        static let bottom: CGFloat = 24
        /// Space between the text lines.
        static let spacing: CGFloat = 8
        /// The larger space below the image.
        static let afterIcon: CGFloat = 12
    }

    /// The bundle's artwork and the native text that describes it.
    private let artwork: NSImageView
    /// The name, version and any supplied copyright in reading order.
    private let labels: [NSTextField]

    /// Fits the supplied application icon, identity and optional copyright at the native fixed width.
    package init(icon: NSImage, name: String, version: String, copyright: String, nameFont: NSFont, detailFont: NSFont, nameInk: NSColor, detailInk: NSColor) {
        artwork = NSImageView(image: icon)
        var shown = [Self.label(name, font: nameFont, ink: nameInk), Self.label(version, font: detailFont, ink: detailInk)]
        if !copyright.isEmpty {
            shown.append(Self.label(copyright, font: detailFont, ink: detailInk))
        }
        labels = shown
        super.init(frame: .zero)
        artwork.imageScaling = .scaleProportionallyUpOrDown
        artwork.setAccessibilityElement(false)
        addSubview(artwork)
        labels.forEach(addSubview)
    }

    /// The content is built from the current bundle rather than a nib.
    package required init?(coder: NSCoder) { nil }

    /// The presentation stacks artwork and text from the top of the window.
    override package var isFlipped: Bool { true }

    /// The recommended content size for a fixed reference window.
    package var fittedSize: CGSize {
        let height = heights(for: Metrics.width - 2 * Metrics.side).reduce(0, +)
        let spacing = Metrics.spacing * CGFloat(labels.count - 1)
        return CGSize(width: Metrics.width, height: Metrics.top + Metrics.iconSide + Metrics.afterIcon + height + spacing + Metrics.bottom)
    }

    /// Keeps a square icon and uses the same wrapped text height as the fitted window.
    override package func layout() {
        super.layout()
        artwork.frame = CGRect(x: (bounds.width - Metrics.iconSide) / 2, y: Metrics.top, width: Metrics.iconSide, height: Metrics.iconSide)
        let width = max(0, bounds.width - 2 * Metrics.side)
        var y = artwork.frame.maxY + Metrics.afterIcon
        for (label, height) in zip(labels, heights(for: width)) {
            label.frame = CGRect(x: Metrics.side, y: y, width: width, height: height)
            y += height + Metrics.spacing
        }
    }

    /// Measures the native wrapping cells inside the content width.
    private func heights(for width: CGFloat) -> [CGFloat] {
        labels.map { label in
            let column = CGRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)
            return (label.cell?.cellSize(forBounds: column).height ?? 0).rounded(.up)
        }
    }

    /// A centred native label whose version or copyright can be selected and copied.
    private static func label(_ text: String, font: NSFont, ink: NSColor) -> NSTextField {
        let label = DetailsSelectableLabel(wrappingLabelWithString: text)
        label.font = font
        label.textColor = ink
        label.alignment = .center
        label.isSelectable = true
        return label
    }
}

/// A read-only, selectable source document showing the original text without transformation.
package final class ReferenceTextView: NSScrollView {
    /// The selectable body, held over updates to its text.
    private let body: NSTextView

    /// The content scrolls vertically and can be selected and copied.
    package init(text: String, title: String, font: NSFont, size: CGSize) {
        let frame = CGRect(origin: .zero, size: size)
        body = NSTextView(frame: frame)
        super.init(frame: frame)
        hasVerticalScroller = true
        autoresizingMask = [.width, .height]
        body.isEditable = false
        body.isSelectable = true
        body.isRichText = false
        body.font = font
        body.autoresizingMask = [.width]
        body.string = text
        body.setAccessibilityLabel(title)
        documentView = body
    }

    /// The reading view is built with its document.
    package required init?(coder: NSCoder) { nil }
}
