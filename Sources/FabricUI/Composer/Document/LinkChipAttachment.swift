internal import AppKit
internal import FabricComponents
internal import FabricCore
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

    /// Chips decode only their own classes.
    override static var supportsSecureCoding: Bool { true }

    /// The chip for `url`.
    init(url: LinkURL) {
        self.url = url
        super.init(data: nil, ofType: nil)
        configureGlyph()
    }

    /// Decodes a chip; an address that is no longer allowed makes no chip.
    required init?(coder: NSCoder) {
        guard let address = coder.decodeObject(of: NSString.self, forKey: Self.addressKey) as String?, let url = try? LinkURL(address) else {
            return nil
        }
        self.url = url
        super.init(data: nil, ofType: nil)
        configureGlyph()
    }

    /// Encodes the address.
    override func encode(with coder: NSCoder) {
        coder.encode(url.rawValue as NSString, forKey: Self.addressKey)
    }

    /// The key the address archives under.
    private static let addressKey = "address"

    /// Draws the icon and the address without its scheme.
    private func configureGlyph() {
        let glyph = ComposerLinkChipGlyph.render(
            ComposerLinkChipGlyph.label(of: url.rawValue), font: FabricFont.font(.composerText), ink: FabricColor.color(.link),
            fill: FabricColor.color(.activityPillFill))
        image = glyph.image
        bounds = glyph.bounds
    }
}
