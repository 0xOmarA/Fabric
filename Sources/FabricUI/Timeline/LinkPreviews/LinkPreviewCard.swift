package import AppKit
package import FabricAPI
package import FabricMedia
internal import FabricProtocol
internal import FabricStrings

/// One link preview as a message row shows it (DESIGN C42; ES 1.5.8): the homeserver's OpenGraph answer for a link of
/// the message and, when the page has one, its image as the media repository decoded it. Every text is user content
/// from the page; none of it is logged.
nonisolated package struct LinkPreviewCard {
    /// The previewed page; pressing the card opens it.
    package let url: PreviewURL
    /// The site's name: `og:site_name`, else the URL's host.
    package let site: String
    /// `og:title`.
    package let title: String?
    /// `og:description`.
    package let summary: String?
    /// The page's image, decoded, when it loaded.
    package let image: LinkPreviewCardImage?
    /// Where the server stored the page's image and its declared size, while the card shows it: what the media viewer
    /// fetches when the image is clicked (DESIGN.md C71).
    package let picture: PreviewImage?

    /// The card of `preview` with `image`, its decoded `og:image` if any.
    package init(_ preview: LinkPreview, image: CGImage?) {
        url = preview.url
        site = Self.site(of: preview)
        title = preview.title.map(Self.oneLine)
        summary = preview.summary.map(Self.oneLine)
        self.image = image.map { LinkPreviewCardImage(image: $0, declared: preview.image?.size ?? .absent) }
        picture = image == nil ? nil : preview.image
    }

    /// The name of the site: the page's own, else the host of its URL, else the URL.
    static func site(of preview: LinkPreview) -> String {
        if let name = preview.siteName.map(oneLine), !name.isEmpty {
            return name
        }
        return URL(string: preview.url.text)?.host(percentEncoded: false) ?? preview.url.text
    }

    /// `text` with its runs of white space and line breaks folded to single spaces, so a page's title never draws as
    /// several paragraphs.
    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    /// The name VoiceOver reads for the card: its title (the description, else the site, when it has none), its site,
    /// then its description when the title did not already say it.
    package var accessibilityName: String {
        let heading = title ?? summary ?? site
        guard let summary, title != nil else {
            return L10n.linkPreviewLabel(title: heading, site: site)
        }
        return L10n.linkPreviewLabelWithDescription(title: heading, site: site, description: summary)
    }
}

/// A preview's image and how the card draws it.
nonisolated package struct LinkPreviewCardImage {
    /// The decoded image.
    package let image: CGImage
    /// How the card places it.
    package let placement: LinkPreviewImagePlacement

    /// The image `image`, whose page declared `declared`: under the text at the card's width when the image is at least
    /// 400 wide (the page's declared width, else the decoded one), an 80 pt thumbnail otherwise.
    init(image: CGImage, declared: DeclaredSize) {
        self.image = image
        let declaredWidth: Int? = if case .valid(let size) = declared { size.width } else { nil }
        let wide = (declaredWidth ?? image.width) >= LinkPreviewCardLayout.wideImageWidth
        placement = wide ? .wide(aspect: CGFloat(image.width) / CGFloat(max(image.height, 1))) : .thumbnail
    }
}

/// Where a card draws its image.
nonisolated package enum LinkPreviewImagePlacement: Sendable, Equatable {
    /// Under the text at the card's width, keeping `aspect` (width over height) up to 220 pt tall.
    case wide(aspect: CGFloat)
    /// An 80 pt square at the trailing side of the text.
    case thumbnail
}

/// The geometry of one card in a text column (DESIGN C42, tokens `linkPreview`, `mediaRadius`): at most 420 pt wide,
/// its content inset 10 pt; the site's name on one line, the title on up to two, the description on up to three; the
/// image under the text or as a trailing thumbnail. Frames are in the card's flipped coordinates; the text is measured
/// with the card's fonts, so the height a row reserves for the card is the height it draws.
nonisolated package struct LinkPreviewCardLayout: Equatable {
    /// The widest card.
    package static let widestCard: CGFloat = 420
    /// The inset of the card's content.
    package static let inset: CGFloat = 10
    /// The space between the card's lines.
    package static let lineGap: CGFloat = 2
    /// The thumbnail's side.
    package static let thumbnailSide: CGFloat = 80
    /// The space between the text and the thumbnail or the image under it.
    package static let imageGap: CGFloat = 8
    /// The tallest image under the text.
    package static let tallestImage: CGFloat = 220
    /// The width from which an image is drawn under the text.
    package static let wideImageWidth = 400
    /// The hide button's side, in the card's top trailing corner.
    package static let hideSide: CGFloat = 20
    /// The space above each card, under the text or the card before it (`blockAbove`).
    package static let above: CGFloat = 6
    /// The site line's height at the standard text size.
    static let siteLine: CGFloat = 16

    /// The text size the card's text follows, the transcript's (DESIGN 2.2's "× s" roles).
    package let scale: TranscriptScale
    /// The card's size.
    package let size: CGSize
    /// The site's name.
    package let site: CGRect
    /// The title, when the card has one.
    package let title: CGRect?
    /// The description, when the card has one.
    package let summary: CGRect?
    /// The image, when the card has one.
    package let image: CGRect?
    /// The hide button.
    package let hide: CGRect

    /// The layout of `card` in a text column `column` wide, its text at `scale`.
    package init(_ card: LinkPreviewCard, column: CGFloat, scale: TranscriptScale = .standard) {
        self.scale = scale
        let siteLine = Self.line(.linkPreviewSite, scale: scale)
        let width = max(min(Self.widestCard, column), Self.thumbnailSide + 2 * Self.inset + 40)
        let inner = width - 2 * Self.inset
        let thumbnail = card.image?.placement == .thumbnail
        let textWidth = thumbnail ? inner - Self.thumbnailSide - Self.imageGap : inner
        var y = Self.inset
        site = CGRect(x: Self.inset, y: y, width: max(textWidth - Self.hideSide - 4, 0), height: siteLine)
        y += siteLine
        if let text = card.title {
            let height = Self.height(of: text, role: .linkPreviewTitle, width: textWidth, scale: scale, most: 2)
            title = CGRect(x: Self.inset, y: y + Self.lineGap, width: textWidth, height: height)
            y += Self.lineGap + height
        } else {
            title = nil
        }
        if let text = card.summary {
            let height = Self.height(of: text, role: .linkPreviewDescription, width: textWidth, scale: scale, most: 3)
            summary = CGRect(x: Self.inset, y: y + Self.lineGap, width: textWidth, height: height)
            y += Self.lineGap + height
        } else {
            summary = nil
        }
        switch card.image?.placement {
        case .thumbnail:
            image = CGRect(x: width - Self.inset - Self.thumbnailSide, y: Self.inset, width: Self.thumbnailSide, height: Self.thumbnailSide)
            y = max(y, Self.inset + Self.thumbnailSide)
        case .wide(let aspect):
            let height = min((inner / max(aspect, 0.1)).rounded(), Self.tallestImage)
            image = CGRect(x: Self.inset, y: y + Self.imageGap, width: inner, height: height)
            y += Self.imageGap + height
        case nil:
            image = nil
        }
        size = CGSize(width: width, height: y + Self.inset)
        hide = CGRect(x: width - Self.hideSide - 4, y: 4, width: Self.hideSide, height: Self.hideSide)
    }

    /// The height of the cards `cards` under a message's text in a column `column` wide at `scale`, each with the space
    /// above it; zero without cards.
    package static func height(of cards: [LinkPreviewCard], column: CGFloat, scale: TranscriptScale = .standard) -> CGFloat {
        cards.reduce(0) { total, card in total + above + LinkPreviewCardLayout(card, column: column, scale: scale).size.height }
    }

    /// The line height of `role` at `scale`: the role's exact one (the title's 20.5, the description's 18), the site
    /// line's 16, each times the scale's factor.
    static func line(_ role: TextRole, scale: TranscriptScale) -> CGFloat {
        role.style.lineHeight(at: scale) ?? TextScaling.roundedToHalf(siteLine * scale.factor)
    }

    /// The height of `text` in `role`'s font at `width` and `scale`: whole lines, at least one, at most `most`.
    private static func height(of text: String, role: TextRole, width: CGFloat, scale: TranscriptScale, most: Int) -> CGFloat {
        let line = line(role, scale: scale)
        let bounds = (text as NSString).boundingRect(
            with: CGSize(width: max(width, 1), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin],
            attributes: attributes(role: role, scale: scale, colour: nil))
        let lines = min(max(Int((bounds.height / line - 0.01).rounded(.up)), 1), most)
        return CGFloat(lines) * line
    }

    /// The attributes of a card's text in `role` at `scale`, in `colour` when drawing; the text takes the direction its
    /// own characters give it.
    static func attributes(role: TextRole, scale: TranscriptScale, colour: NSColor?) -> [NSAttributedString.Key: Any] {
        let line = line(role, scale: scale)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = line
        paragraph.maximumLineHeight = line
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = .natural
        paragraph.baseWritingDirection = .natural
        var attributes: [NSAttributedString.Key: Any] = [.font: FabricFont.font(role, scale: scale), .paragraphStyle: paragraph]
        if let colour {
            attributes[.foregroundColor] = colour
        }
        return attributes
    }
}
