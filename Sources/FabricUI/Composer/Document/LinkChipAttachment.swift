internal import AppKit
internal import FabricComponents
internal import FabricRichText

/// A link whose text is its own address, as a rich paste brings one, shown as Slack's link chip: one attachment
/// character, so the caret steps over it and one Backspace deletes it. It sends, copies and saves as the link it was.
///
/// ```swift
/// let chip = LinkChipAttachment(url: try LinkURL("https://example.com/docs"))
/// storage.insert(NSAttributedString(attachment: chip), at: caret)
/// ```
nonisolated final class LinkChipAttachment: NSTextAttachment {
    /// The address, which is also the link's text.
    let url: LinkURL
    /// A local drawing hint. Never archived or used as the link's text.
    private let label: String?

    /// Chips decode only their own classes.
    override static var supportsSecureCoding: Bool { true }

    init(url: LinkURL, label: String? = nil) {
        self.url = url
        self.label = label
        super.init(data: nil, ofType: nil)
        configureGlyph()
    }

    /// Decodes a chip; an address that is no longer allowed makes no chip.
    required init?(coder: NSCoder) {
        guard let address = coder.decodeObject(of: NSString.self, forKey: Self.addressKey) as String?, let url = try? LinkURL(address) else {
            return nil
        }
        self.url = url
        label = nil
        super.init(data: nil, ofType: nil)
        configureGlyph()
    }

    /// Encodes the address.
    override func encode(with coder: NSCoder) {
        coder.encode(url.rawValue as NSString, forKey: Self.addressKey)
    }

    /// The key the address archives under.
    private static let addressKey = "address"

    /// The chip cut to the last line width it was laid out in, kept while that width holds.
    private var fitted: (width: CGFloat, image: NSImage, bounds: CGRect)?

    /// Draws the icon and the address without its scheme.
    private func configureGlyph() {
        let glyph = glyph(widest: .greatestFiniteMagnitude)
        image = glyph.image
        bounds = glyph.bounds
    }

    /// The chip at most `widest` across.
    private func glyph(widest: CGFloat) -> (image: NSImage, bounds: CGRect) {
        ComposerLinkChipGlyph.render(
            label ?? ComposerLinkChipGlyph.label(of: url.rawValue), font: FabricFont.font(.composerText), ink: FabricColor.color(.link),
            fill: FabricColor.color(.activityPillFill), widest: widest)
    }

    /// The chip as wide as its line allows, as Slack cuts a long one at the window's edge.
    private func fit(to line: CGFloat) -> (image: NSImage, bounds: CGRect) {
        guard line > 0, line < bounds.width else {
            return (image ?? NSImage(), bounds)
        }
        if let fitted, fitted.width == line {
            return (fitted.image, fitted.bounds)
        }
        let cut = glyph(widest: line)
        fitted = (line, cut.image, cut.bounds)
        return cut
    }

    /// A chip wider than its line is cut to the line.
    override func attachmentBounds(
        for attributes: [NSAttributedString.Key: Any], location: any NSTextLocation, textContainer: NSTextContainer?,
        proposedLineFragment: CGRect, position: CGPoint
    ) -> CGRect {
        fit(to: proposedLineFragment.width).bounds
    }

    /// The chip drawn at the width its bounds were given.
    override func image(
        for bounds: CGRect, attributes: [NSAttributedString.Key: Any], location: any NSTextLocation, textContainer: NSTextContainer?
    ) -> NSImage? {
        if let fitted, fitted.bounds.width == bounds.width {
            return fitted.image
        }
        return image
    }
}
