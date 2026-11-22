package import AppKit

/// The exact type used to measure and draw the text on a link preview.
nonisolated package struct LinkPreviewType {
    /// The font used on the card.
    package let font: NSFont
    /// The baseline pitch, in points.
    package let lineHeight: CGFloat
    /// The maximum number of rendered lines.
    package let lineLimit: Int

    /// Creates the type of a label used in both measurement and drawing.
    package init(font: NSFont, lineHeight: CGFloat, lineLimit: Int) {
        self.font = font
        self.lineHeight = lineHeight
        self.lineLimit = lineLimit
    }

    /// The same wrapping and writing direction for AppKit measurement and native labels.
    package func attributes(colour: NSColor? = nil) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = .natural
        paragraph.baseWritingDirection = .natural
        var attributes: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: paragraph]
        if let colour {
            attributes[.foregroundColor] = colour
        }
        return attributes
    }

    /// Applies the same type used in measurement to a drawn native label.
    package func labelled(_ text: String, colour: NSColor) -> NSAttributedString {
        NSAttributedString(string: text, attributes: attributes(colour: colour))
    }

    /// The height of the shown whole lines, capped at the label's line limit.
    func height(of text: String, width: CGFloat) -> CGFloat {
        let bounds = (text as NSString).boundingRect(
            with: CGSize(width: max(width, 1), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin], attributes: attributes())
        let lines = min(max(Int((bounds.height / lineHeight - 0.01).rounded(.up)), 1), lineLimit)
        return CGFloat(lines) * lineHeight
    }
}

/// The card, labels, image and Hide Preview button measured in one column (DESIGN C42).
nonisolated package struct LinkPreviewLayout: Equatable {
    /// The placement chosen for the image by the app's preview model.
    nonisolated package enum PicturePlacement: Equatable, Sendable {
        /// Uses the authored crop below the text.
        case wide
        /// Preserves the square thumbnail at the trailing side.
        case thumbnail
    }

    /// Largest card and height of the image beneath its words.
    package static let widestCard: CGFloat = 420
    /// The maximum height of a wide image.
    private static let tallestImage: CGFloat = 220
    /// The C42 crop shared by all wide previews, regardless of the source aspect.
    private static let wideCrop: CGFloat = 1.91
    /// A page that declares at least this many image pixels uses the full-width placement.
    package static let wideImageWidth = 400
    /// Space between a card and the text or previous card.
    package static let above: CGFloat = 6
    /// The card's padding on each side.
    private static let inset: CGFloat = 10
    /// The gap between text roles.
    private static let lineGap: CGFloat = 2
    /// The maximum side of a leading or trailing thumbnail.
    private static let thumbnailSide: CGFloat = 80
    /// The gap from an image to the text.
    private static let imageGap: CGFloat = 8
    /// The hit size of Hide Preview.
    private static let hideSide: CGFloat = 20
    /// The inset of Hide Preview from the outside edge.
    private static let hideInset: CGFloat = 4
    /// The minimum text width used by the card's narrow layout.
    private static let minimumText: CGFloat = 40

    /// The size that the document reserves for the card.
    package let size: CGSize
    /// The site name's rectangle.
    package let site: CGRect
    /// The linked page's title when supplied.
    package let title: CGRect?
    /// The page's description when supplied.
    package let summary: CGRect?
    /// The image reservation when a picture is shown.
    package let image: CGRect?
    /// The Hide Preview action, in the card's coordinates.
    package let hide: CGRect

    /// Frames are measured in flipped coordinates from the leading edge.
    package init(
        column: CGFloat, siteLine: CGFloat, title: String?, titleType: LinkPreviewType, summary: String?,
        summaryType: LinkPreviewType, image placement: PicturePlacement?
    ) {
        let width = max(min(Self.widestCard, column), Self.thumbnailSide + 2 * Self.inset + Self.minimumText)
        hide = CGRect(x: width - Self.hideSide - Self.hideInset, y: Self.hideInset, width: Self.hideSide, height: Self.hideSide)
        let inner = width - 2 * Self.inset
        let textWidth = placement == .thumbnail ? inner - Self.thumbnailSide - Self.imageGap : inner
        site = CGRect(x: Self.inset, y: Self.inset, width: max(textWidth - Self.hideSide - Self.hideInset, 0), height: siteLine)
        let title = Self.line(title, type: titleType, below: site.maxY, width: textWidth)
        self.title = title
        let summary = Self.line(summary, type: summaryType, below: title?.maxY ?? site.maxY, width: textWidth)
        self.summary = summary
        let textBottom = summary?.maxY ?? title?.maxY ?? site.maxY
        switch placement {
        case .thumbnail:
            image = CGRect(
                x: width - Self.inset - Self.thumbnailSide, y: max(Self.inset, hide.maxY + Self.imageGap),
                width: Self.thumbnailSide, height: Self.thumbnailSide)
        case .wide:
            let height = min((inner / Self.wideCrop * 2).rounded() / 2, Self.tallestImage)
            image = CGRect(x: Self.inset, y: textBottom + Self.imageGap, width: inner, height: height)
        case nil:
            image = nil
        }
        size = CGSize(width: width, height: max(textBottom, image?.maxY ?? textBottom) + Self.inset)
    }

    /// Places a laid-out part in the host's reading direction, using the width that measured it.
    package func frame(_ part: CGRect?, direction: NSUserInterfaceLayoutDirection) -> CGRect {
        guard let part else { return .zero }
        guard direction == .rightToLeft else { return part }
        return CGRect(x: size.width - part.maxX, y: part.minY, width: part.width, height: part.height)
    }

    /// A label below its predecessor, measured at its available width.
    private static func line(_ string: String?, type: LinkPreviewType, below bottom: CGFloat, width: CGFloat) -> CGRect? {
        guard let string else { return nil }
        return CGRect(x: inset, y: bottom + lineGap, width: width, height: type.height(of: string, width: width))
    }
}
