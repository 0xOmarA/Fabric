package import AppKit
package import FabricComponents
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
        placement = wide ? .wide : .thumbnail
    }
}

/// Where a card draws its image.
nonisolated package enum LinkPreviewImagePlacement: Sendable, Equatable {
    /// Under the text at the card's measured crop.
    case wide
    /// An 80 pt square at the trailing side of the text.
    case thumbnail
}

/// Adapts the transcript's font roles and cards to the shared C42 layout.
nonisolated package struct LinkPreviewCardLayout: Equatable {
    /// The cap also sets the size of the decoded media request.
    package static let widestCard = LinkPreviewLayout.widestCard
    /// Pages declare an image width; wide images sit below the card's text.
    package static let wideImageWidth = LinkPreviewLayout.wideImageWidth
    /// The separation from the body and between drawn cards.
    package static let above = LinkPreviewLayout.above
    /// The site line's height at the standard text size.
    private static let siteLine: CGFloat = 16

    /// The scale used for the text measured by this layout.
    package let scale: TranscriptScale
    /// The measured face and controls.
    package let geometry: LinkPreviewLayout
    /// The frame reserved by the row.
    package var size: CGSize { geometry.size }
    /// The frames of the three labels.
    package var site: CGRect { geometry.site }
    /// The title measured under the site name.
    package var title: CGRect? { geometry.title }
    /// The summary measured under the title.
    package var summary: CGRect? { geometry.summary }
    /// The pictures and controls the callers place.
    package var image: CGRect? { geometry.image }
    /// The card's Hide Preview target.
    package var hide: CGRect { geometry.hide }

    /// Measures one link preview with the transcript's current style.
    package init(_ card: LinkPreviewCard, column: CGFloat, scale: TranscriptScale = .standard) {
        self.scale = scale
        let picture: LinkPreviewLayout.PicturePlacement? = switch card.image?.placement {
        case .wide: .wide
        case .thumbnail: .thumbnail
        case nil: nil
        }
        geometry = LinkPreviewLayout(
            column: column, siteLine: Self.line(.linkPreviewSite, scale: scale), title: card.title,
            titleType: Self.type(.linkPreviewTitle, scale: scale, lineLimit: 2), summary: card.summary,
            summaryType: Self.type(.linkPreviewDescription, scale: scale, lineLimit: 3), image: picture)
    }

    /// The row reserves the sum of the same card heights and gaps used to place their native controls.
    package static func height(of cards: [LinkPreviewCard], column: CGFloat, scale: TranscriptScale = .standard) -> CGFloat {
        cards.reduce(0) { total, card in total + above + LinkPreviewCardLayout(card, column: column, scale: scale).size.height }
    }

    /// The role's defined line height, or the scaled site line.
    private static func line(_ role: TextRole, scale: TranscriptScale) -> CGFloat {
        role.style.lineHeight(at: scale) ?? TextScaling.roundedToHalf(siteLine * scale.factor)
    }

    /// The type settings shared by measurement and the drawn label.
    static func type(_ role: TextRole, scale: TranscriptScale, lineLimit: Int) -> LinkPreviewType {
        LinkPreviewType(font: FabricFont.font(role, scale: scale), lineHeight: line(role, scale: scale), lineLimit: lineLimit)
    }

    /// The card's measured font and paragraph style in its current display colour.
    static func attributes(role: TextRole, scale: TranscriptScale, colour: NSColor?) -> [NSAttributedString.Key: Any] {
        type(role, scale: scale, lineLimit: 1).attributes(colour: colour)
    }
}
