package import AppKit

/// Seats gallery samples below their captions on the supplied sheet and cell surfaces.
package final class GallerySheetLayoutView: AppKitFormSurface {
    /// The gap between a caption and its sample.
    private let padding: CGFloat
    /// The reserved caption height at the top of a cell.
    private let captionHeight: CGFloat
    /// The caption's insets inside a cell.
    private static let captionInset = CGPoint(x: 8, y: 4)

    /// Fills the sheet behind the samples and leaves coordinate origin at its top left.
    package init(
        frame: CGRect, padding: CGFloat, captionHeight: CGFloat, fill: @escaping (NSAppearance) -> NSColor
    ) {
        self.padding = padding
        self.captionHeight = captionHeight
        super.init(radius: 0) { (fill($0), nil, nil) }
        self.frame = frame
    }

    /// Gallery sheets are built in code.
    package required init?(coder: NSCoder) { nil }

    /// Places a caption and sample on a separate backing plate within the cell.
    package func add(
        _ sample: NSView, caption title: String, font: NSFont, ink: NSColor, background: NSView, in rect: CGRect
    ) {
        background.frame = rect
        addSubview(background)

        let inset = Self.captionInset
        let caption = NSTextField(labelWithString: title)
        caption.font = font
        caption.textColor = ink
        caption.frame = CGRect(x: rect.minX + inset.x, y: rect.minY + inset.y, width: rect.width - 2 * inset.x, height: captionHeight)
        addSubview(caption)

        let size = sample.frame.size
        sample.frame.origin = CGPoint(x: rect.midX - size.width / 2, y: rect.minY + captionHeight + padding)
        addSubview(sample)
    }
}
