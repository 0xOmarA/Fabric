package import FabricComponents
package import AppKit
internal import FabricStrings

/// What an attachment chip shows (DESIGN.md 3.11.8, Slack's `composer/009`, `020` and `059`): a file's coloured
/// file-type tile, its name and its type ("PDF", "File"), or an image's or a video's thumbnail, a video's with its
/// length.
nonisolated package struct ComposerChipContent: Sendable, Equatable {
    /// The file's name, or "Pasted image".
    package let name: String
    /// The type line under the name, Slack's: "PDF", "Zip", "Plain Text" or "File".
    package let detail: String
    /// The file's size as the system writes it ("2.4 MB"), for VoiceOver; empty when unknown.
    package let byteCount: String
    /// The raw bytes, if available when the chip entered the draft.
    package let bytes: Int64?
    /// The file's kind, which colours its tile.
    package let kind: ComposerFileKind
    /// Whether the chip is an image or video thumbnail (60 x 60) rather than a file tile (232 x 60).
    package let isVisual: Bool
    /// Whether the thumbnail is a video's, which carries its length.
    package let isVideo: Bool

    /// A chip from its parts.
    package init(
        name: String, detail: String, byteCount: String = "", bytes: Int64? = nil,
        kind: ComposerFileKind = .generic, isVisual: Bool, isVideo: Bool = false
    ) {
        self.name = name
        self.detail = detail
        self.byteCount = byteCount
        self.bytes = bytes
        self.kind = kind
        self.isVisual = isVisual || isVideo
        self.isVideo = isVideo
    }

    /// The chip of `attachment`, its size read with `size` (the file's byte count, if known).
    package init(attachment: ComposerAttachment, size: (URL) -> Int64?) {
        switch attachment {
        case .file(let url):
            let kind = ComposerFileKind(url: url)
            let count = size(url)
            let summary = count.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
            self.init(
                name: url.lastPathComponent, detail: kind.typeLine, byteCount: summary, bytes: count, kind: kind, isVisual: Self.isVisual(url),
                isVideo: Self.isVideo(url))
        case .image(let data, _):
            let bytes = Int64(data.count)
            self.init(
                name: L10n.composerPastedImage(), detail: "", byteCount: ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file),
                bytes: bytes, isVisual: true)
        }
    }

    /// The extensions of the photos and videos a chip shows as a thumbnail, and Photos… offers.
    package static let visualExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tif", "tiff", "bmp", "mov", "mp4", "m4v"]

    /// The extensions of the videos among them.
    package static let videoExtensions: Set<String> = ["mov", "mp4", "m4v"]

    /// The preparation path checks the same raw size against the advertised limit.
    package func exceeds(limit: Int64) -> Bool {
        bytes.map { $0 > limit } ?? false
    }

    /// Whether `url` names a photo or a video.
    package static func isVisual(_ url: URL) -> Bool {
        visualExtensions.contains(url.pathExtension.lowercased())
    }

    /// Whether `url` names a video.
    package static func isVideo(_ url: URL) -> Bool {
        videoExtensions.contains(url.pathExtension.lowercased())
    }

    /// The chip's size.
    package var size: CGSize {
        isVisual ? CGSize(width: ComposerLayout.chipHeight, height: ComposerLayout.chipHeight) : CGSize(width: ComposerAttachmentMetrics.fileWidth, height: ComposerLayout.chipHeight)
    }

    /// What VoiceOver reads for the chip: "spec.pdf, PDF, 2.4 MB".
    package var spoken: String {
        [name, detail, byteCount].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// The rows `chips` wrap into in a band `width` wide, 8 pt apart.
    package static func rows(of chips: [ComposerChipContent], width: CGFloat) -> Int {
        ComposerAttachmentBand.rowCount(widths: chips.map { $0.size.width }, available: width)
    }
}

/// A file's kind as Slack's chip tells it: the tile's colour and the type line under the name.
nonisolated package enum ComposerFileKind: Sendable, Equatable {
    /// A PDF: Slack's red tile.
    case pdf
    /// An archive: "Zip".
    case archive
    /// Plain text: "Plain Text".
    case text
    /// Anything else: "File", or an image's or video's own chip.
    case generic

    /// The kind of the file at `url`, by its extension.
    package init(url: URL) {
        switch url.pathExtension.lowercased() {
        case "pdf": self = .pdf
        case "zip", "gz", "tgz", "tar", "7z", "rar", "bz2", "xz": self = .archive
        case "txt", "text", "md", "log": self = .text
        default: self = .generic
        }
    }

    /// The type line Slack writes under the name.
    var typeLine: String {
        switch self {
        case .pdf: L10n.composerFileKindPdf()
        case .archive: L10n.composerFileKindZip()
        case .text: L10n.composerFileKindText()
        case .generic: L10n.composerFileKindFile()
        }
    }

    /// The tile's colour role: Slack's red for a PDF, its brighter blue for plain text, its blue for every other file.
    package var tile: ColourRole {
        switch self {
        case .pdf: .fileTilePDF
        case .text: .fileTileText
        case .archive, .generic: .fileTileGeneric
        }
    }
}

/// Keep only a small set of decoded posters per surface. The selection identifies pasted
/// images without hashing or retaining their original bytes. Files can change on disk.
final class ComposerChipPreviews {
    private struct Entry {
        weak var selection: DraftFiles?
        let index: Int
        let revision: Revision
        let image: CGImage
        let seconds: Double?
    }

    nonisolated enum Revision: Equatable {
        case pasted
        case file(volume: UInt64, number: UInt64, bytes: Int64, modified: Date)

        var byteCount: Int64? {
            if case .file(_, _, let bytes, _) = self { return bytes }
            return nil
        }
    }

    private var entries: [Entry] = []

    /// Read the file identity together with the size the upload limit needs anyway.
    /// A URL's cached resource values can outlive a replacement at that path.
    nonisolated static func revision(of attachment: ComposerAttachment) -> Revision? {
        guard case .file(let url) = attachment else { return .pasted }
        guard ComposerChipContent.isVisual(url), let info = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)),
            info[.type] as? FileAttributeType == .typeRegular,
            let volume = info[.systemNumber] as? NSNumber, let number = info[.systemFileNumber] as? NSNumber,
            let bytes = info[.size] as? NSNumber, let modified = info[.modificationDate] as? Date else { return nil }
        return .file(volume: volume.uint64Value, number: number.uint64Value, bytes: bytes.int64Value, modified: modified)
    }

    /// An already decoded poster belongs in the first frame of the resumed draft.
    func cached(at index: Int, in selection: DraftFiles?, revision: Revision?) -> (image: CGImage, seconds: Double?)? {
        guard let selection, let revision,
            let position = entries.firstIndex(where: { $0.selection === selection && $0.index == index && $0.revision == revision }) else { return nil }
        let hit = entries.remove(at: position)
        entries.append(hit)
        return (hit.image, hit.seconds)
    }

    @concurrent nonisolated private static func stillCurrent(_ revision: Revision, for attachment: ComposerAttachment) async -> Bool {
        Self.revision(of: attachment) == revision
    }

    /// Validate both sides of a read so a file edited mid-decode won't seed the next visit.
    func load(
        _ attachment: ComposerAttachment, at index: Int, in selection: DraftFiles?, revision: Revision?, video: Bool,
        thumbnail: @Sendable (ComposerAttachment) async -> CGImage?, length: @Sendable (URL) async -> Double?
    ) async -> (CGImage?, Double?) {
        let image = await thumbnail(attachment)
        var seconds: Double?
        if video, case .file(let url) = attachment { seconds = await length(url) }
        if let selection, let revision, let image, !video || seconds != nil, await Self.stillCurrent(revision, for: attachment) {
            entries.removeAll { $0.selection == nil || ($0.selection === selection && $0.index == index) }
            if entries.count == 24 { entries.removeFirst() }
            entries.append(Entry(selection: selection, index: index, revision: revision, image: image, seconds: seconds))
        }
        return (image, seconds)
    }
}

/// Keeps the app attachment identity beside the kit's chip. Media acquisition stays with the composer.
package final class ComposerChipView: ComposerAttachmentChip {
    /// The data used when arranging and speaking this chip.
    package let content: ComposerChipContent
    /// The draft attachment the chip removes.
    package let attachment: ComposerAttachment

    /// Supplies the draft's data, theme roles and local Remove action.
    package init(content: ComposerChipContent, attachment: ComposerAttachment, image: NSImage?) {
        self.content = content
        self.attachment = attachment
        let remove = IconButton(
            image: SlackAttachGlyph.timesSmall.image(side: Self.removeGlyphSide), tint: .iconButtonGlyphHover, label: L10n.composerRemoveAttachment(),
            shape: .circle(side: ComposerAttachmentMetrics.removeTarget))
        remove.drawsPlate = false
        let style = ComposerAttachmentChipStyle(
            colours: (
                FabricColor.color(.cardBackground), FabricColor.color(.attachmentChipEdge), FabricColor.color(content.isVisual ? .tileFill : content.kind.tile),
                FabricColor.color(.mediaDim)),
            ink: (FabricColor.color(.bodyText), FabricColor.color(.metaText), FabricColor.color(.onPrimary)),
            fonts: (
                FabricFont.font(size: ComposerAttachmentMetrics.nameSize, weight: .bold, design: .standard),
                FabricFont.font(size: ComposerAttachmentMetrics.detailSize, weight: .regular, design: .standard),
                FabricFont.font(size: ComposerAttachmentMetrics.durationSize, weight: .bold, design: .standard)),
            glyphs: (
                Self.tileMark(content.kind),
                FabricSymbol.image(SymbolUse(content.isVideo ? .videoFill : .photoFill, ComposerAttachmentMetrics.visualGlyphSide)),
                FabricSymbol.image(SymbolUse(.playFill, ComposerAttachmentMetrics.badgeGlyphSide))),
            hover: (
                FabricColor.color(.attachmentRemoveFill), FabricColor.color(.attachmentHoverDim), FabricColor.color(.attachmentThumbnailRing),
                FabricColor.color(.attachmentChipEdgeHover)))
        super.init(
            name: content.name, detail: content.detail, spoken: content.spoken, visual: content.isVisual, video: content.isVideo,
            image: image, remove: remove, style: style)
        setFailureInk(FabricColor.color(.warningGlyph))
        receivesPointer = { [weak self] point in
            guard let self else { return false }
            let hit = windowHit(at: point)
            return receivesClick(at: point, given: hit) || (removeOverlay.alphaValue > 0 && removeOverlay.receivesClick(at: point, given: hit))
        }
    }

    /// The mark on a file's tile: Slack's PDF mark, its slab T for plain text, else a document.
    private static func tileMark(_ kind: ComposerFileKind) -> NSImage? {
        switch kind {
        case .pdf: SlackFileGlyph.pdfMark.image(side: ComposerAttachmentMetrics.tileSide)
        case .text: SlackTextFileMark.image(side: ComposerAttachmentMetrics.tileSide)
        case .archive, .generic: FabricSymbol.image(SymbolUse(.doc, ComposerAttachmentMetrics.fileIconSide))
        }
    }

    /// Slack's small × in Remove's disc, at the weight Slack draws it there.
    static let removeGlyphSide: CGFloat = 25

    /// The composer assembles its chips in code.
    package required init?(coder: NSCoder) { nil }

    /// Formats and applies a video duration after its poster or metadata arrives.
    package func showLength(_ seconds: Double?) {
        showDuration(seconds.map(Self.lengthText))
    }

    /// Video duration uses the same minute and hour formatting as media playback.
    nonisolated package static func lengthText(_ seconds: Double) -> String {
        ClockText.text(wholeSeconds: Int64(max(seconds, 0).rounded()))
    }
}

extension ComposerChipView: DrawnTooltips {
    /// A thumbnail has no label and long filenames can differ only in the middle.
    /// Preserve the size warning's priority when the attachment is refused.
    package func drawnTooltip(at point: CGPoint) -> (NSView, SlackTooltip)? {
        guard toolTip == nil, !content.name.isEmpty else { return nil }
        return (self, SlackTooltip(content.name, subtitle: content.byteCount.isEmpty ? nil : content.byteCount, placement: .above))
    }
}
