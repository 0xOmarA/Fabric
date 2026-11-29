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
    /// What follows the lines, centred under them at its own size (About's Acknowledgements…); nil for none.
    private let accessory: NSView?

    /// Fits the supplied application icon, identity, optional copyright and optional `accessory` at the native fixed
    /// width.
    package init(
        icon: NSImage, name: String, version: String, copyright: String, nameFont: NSFont, detailFont: NSFont, nameInk: NSColor, detailInk: NSColor,
        accessory: NSView? = nil
    ) {
        artwork = NSImageView(image: icon)
        var shown = [Self.label(name, font: nameFont, ink: nameInk), Self.label(version, font: detailFont, ink: detailInk)]
        if !copyright.isEmpty {
            shown.append(Self.label(copyright, font: detailFont, ink: detailInk))
        }
        labels = shown
        self.accessory = accessory
        super.init(frame: .zero)
        artwork.imageScaling = .scaleProportionallyUpOrDown
        artwork.setAccessibilityElement(false)
        addSubview(artwork)
        labels.forEach(addSubview)
        accessory.map(addSubview)
    }

    /// The content is built from the current bundle rather than a nib.
    package required init?(coder: NSCoder) { nil }

    /// The presentation stacks artwork and text from the top of the window.
    override package var isFlipped: Bool { true }

    /// The recommended content size for a fixed reference window.
    package var fittedSize: CGSize {
        let height = heights(for: Metrics.width - 2 * Metrics.side).reduce(0, +)
        let spacing = Metrics.spacing * CGFloat(labels.count - 1)
        let extra = accessory.map { Metrics.spacing + $0.fittingSize.height } ?? 0
        return CGSize(width: Metrics.width, height: Metrics.top + Metrics.iconSide + Metrics.afterIcon + height + spacing + extra + Metrics.bottom)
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
        if let accessory {
            let size = accessory.fittingSize
            accessory.frame = CGRect(x: ((bounds.width - size.width) / 2).rounded(), y: y, width: size.width, height: size.height)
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
    private let body: ReferenceSourceBody

    /// The space between the window's edge and the text, the failed-read line's (N28M-12).
    package static let textInset: CGFloat = 12

    /// The content scrolls vertically and can be selected and copied.
    package init(text: String, title: String, font: NSFont, size: CGSize) {
        let frame = CGRect(origin: .zero, size: size)
        body = ReferenceSourceBody(frame: frame, source: text)
        super.init(frame: frame)
        hasVerticalScroller = true
        autoresizingMask = [.width, .height]
        body.isEditable = false
        body.isSelectable = true
        body.isRichText = false
        body.font = font
        body.autoresizingMask = [.width]
        body.textContainerInset = NSSize(width: Self.textInset, height: Self.textInset)
        body.string = body.shown
        body.setAccessibilityLabel(title)
        documentView = body
    }

    /// The text as laid out, with its break marks (tests read it back).
    package var shownText: String {
        body.string
    }

    /// Where the text's first line starts in the view, from its top leading corner (tests read it back).
    package var textStart: CGPoint {
        body.textContainerOrigin
    }

    /// The body's layout, for tests that read where its lines break.
    package var bodyLayout: NSLayoutManager? {
        body.layout
    }

    /// What a copy of the characters `range` of the shown text writes (tests read it back).
    package func copied(_ range: NSRange) -> String {
        body.source(of: range)
    }

    /// The reading view is built with its document.
    package required init?(coder: NSCoder) { nil }
}

/// The text of a source document: the stored text shown with a zero-width break mark after each `,`, `:`, `{` and `[`,
/// so a long line of JSON wraps between its tokens instead of inside a key or an ID (N28M-12), and copied without the
/// marks, so a copy is the stored text exactly. A text that already holds the mark is shown as it is, unmarked.
final class ReferenceSourceBody: NSTextView {
    /// The zero-width space, the break mark.
    nonisolated static let mark: Character = "\u{200B}"
    /// The characters a break mark follows.
    nonisolated static let breaksAfter: Set<Character> = [",", ":", "{", "["]

    /// The stored text.
    let source: String
    /// The text shown: `source` with break marks, or `source` itself when it holds a mark of its own.
    let shown: String
    /// The body's own text system, held here so nothing reads it through AppKit's unowned references: the text, its
    /// layout, and a container with no line padding, so the inset alone sets where the text starts.
    let storage = NSTextStorage()
    /// The layout of `storage` in `container`.
    let layout = NSLayoutManager()
    /// The container, as wide as the body.
    let container: NSTextContainer

    /// A body for `source`.
    init(frame: CGRect, source: String) {
        self.source = source
        if source.contains(Self.mark) {
            shown = source
        } else {
            var marked = ""
            for character in source {
                marked.append(character)
                if Self.breaksAfter.contains(character) {
                    marked.append(Self.mark)
                }
            }
            shown = marked
        }
        container = NSTextContainer(size: CGSize(width: frame.width, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        super.init(frame: frame, textContainer: container)
        isVerticallyResizable = true
        isHorizontallyResizable = false
        maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    }

    /// Built in code only.
    required init?(coder: NSCoder) { nil }

    /// The stored text of the shown characters `range`: the shown ones without the break marks this body added.
    func source(of range: NSRange) -> String {
        let piece = (string as NSString).substring(with: range)
        return shown == source ? piece : piece.replacingOccurrences(of: String(Self.mark), with: "")
    }

    /// A copy, a drag or a service gets the stored text of the selection, never the break marks.
    override func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        let text = selectedRanges.map { source(of: $0.rangeValue) }.joined()
        guard !text.isEmpty else {
            return false
        }
        pboard.clearContents()
        return pboard.setString(text, forType: .string)
    }
}
