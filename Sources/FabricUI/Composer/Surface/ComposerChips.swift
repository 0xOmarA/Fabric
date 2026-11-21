internal import FabricComponents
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
    /// The file's kind, which colours its tile.
    package let kind: ComposerFileKind
    /// Whether the chip is an image or video thumbnail (60 x 60) rather than a file tile (232 x 60).
    package let isVisual: Bool
    /// Whether the thumbnail is a video's, which carries its length.
    package let isVideo: Bool

    /// A chip from its parts.
    package init(name: String, detail: String, byteCount: String = "", kind: ComposerFileKind = .generic, isVisual: Bool, isVideo: Bool = false) {
        self.name = name
        self.detail = detail
        self.byteCount = byteCount
        self.kind = kind
        self.isVisual = isVisual || isVideo
        self.isVideo = isVideo
    }

    /// The chip of `attachment`, its size read with `size` (the file's byte count, if known).
    package init(attachment: ComposerAttachment, size: (URL) -> Int64?) {
        switch attachment {
        case .file(let url):
            let kind = ComposerFileKind(url: url)
            let bytes = size(url).map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
            self.init(
                name: url.lastPathComponent, detail: kind.typeLine, byteCount: bytes, kind: kind, isVisual: Self.isVisual(url),
                isVideo: Self.isVideo(url))
        case .image(let data, _):
            self.init(
                name: L10n.composerPastedImage(), detail: "", byteCount: ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file), isVisual: true)
        }
    }

    /// The extensions of the photos and videos a chip shows as a thumbnail, and Photos… offers.
    package static let visualExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tif", "tiff", "bmp", "mov", "mp4", "m4v"]

    /// The extensions of the videos among them.
    package static let videoExtensions: Set<String> = ["mov", "mp4", "m4v"]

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
        isVisual ? CGSize(width: ComposerLayout.chipHeight, height: ComposerLayout.chipHeight) : CGSize(width: 232, height: ComposerLayout.chipHeight)
    }

    /// What VoiceOver reads for the chip: "spec.pdf, PDF, 2.4 MB".
    package var spoken: String {
        [name, detail, byteCount].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// The rows `chips` wrap into in a band `width` wide, 8 pt apart.
    package static func rows(of chips: [ComposerChipContent], width: CGFloat) -> Int {
        var rows = 0
        var x = CGFloat.infinity
        for chip in chips {
            if x + chip.size.width > width {
                rows += 1
                x = 0
            }
            x += chip.size.width + ComposerLayout.chipGap
        }
        return rows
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

    /// The tile's colour role: Slack's red for a PDF, its blue for every other file.
    package var tile: ColourRole {
        self == .pdf ? .fileTilePDF : .fileTileGeneric
    }
}

/// One attachment chip (DESIGN.md 3.11.8, Slack's `composer/020`): `card` fill with a 1 pt `hairline` edge at radius
/// 10; a file shows Slack's 36 pt file-type tile (`fileTilePDF` or `fileTileGeneric`, radius 6) with its white document
/// glyph, its name in 15 pt bold `body` cut in the middle and its type in 13 pt `metaText`; an image or a video shows its
/// thumbnail aspect-filled, and until a thumbnail is read (or when none can be) the photo or video glyph on `tileFill`,
/// so a chip is never blank; a video's frame carries its length bottom leading, a play glyph and "1:32" in white on
/// `mediaDim`, as Slack's clip chip does (`composer/059`). The remove button shows while the chip is hovered or the button
/// has the keyboard (DESIGN.md C56); otherwise it is invisible but stays in the key-view loop, so Tab reaches it and the
/// keyboard can take an attachment out again, and while invisible it takes no click.
package final class ComposerChipView: ComposerFillView {
    /// The file tile's side, Slack's.
    package static let tileSide: CGFloat = 36
    /// The file tile's leading inset, Slack's.
    package static let tileLeading: CGFloat = 13
    /// What the chip shows.
    package let content: ComposerChipContent
    /// The attachment it stands for, which keeps the chip (and its thumbnail) while other chips come and go.
    package let attachment: ComposerAttachment
    /// The file tile's glyph or the thumbnail.
    private let picture = NSImageView()
    /// The photo or video glyph shown while a visual chip has no thumbnail.
    private let glyph = NSImageView()
    /// A video's length over its frame: a play glyph and "1:32" in `onPrimary` on a `mediaDim` capsule.
    package let lengthBadge = ComposerFillView(fill: .mediaDim, radius: 8)
    /// The play glyph on the badge.
    private let playGlyph = NSImageView()
    /// The length on the badge.
    package let length = NSTextField(labelWithString: "")
    /// The tile behind a file's glyph, or the grey behind a visual chip's glyph.
    package let tile: ComposerFillView
    /// The name.
    package let name = NSTextField(labelWithString: "")
    /// The type line.
    package let detail = NSTextField(labelWithString: "")
    /// The remove button.
    package let remove = ComposerSymbolButton(symbol: SymbolUse(.xmarkCircleFill, 20), tint: .glassSecondary, label: L10n.composerRemoveAttachment())
    /// Keeps the chip's Remove action reachable across both overhangs.
    private lazy var removeControl = AttachmentRemoveControl(button: remove)
    /// The parent that supplies the coordinates AppKit passes to hit testing.
    private weak var hitHost: NSView?

    /// A chip of `attachment` showing `content`, with `image` as its thumbnail when it is visual.
    package init(content: ComposerChipContent, attachment: ComposerAttachment, image: NSImage?) {
        self.content = content
        self.attachment = attachment
        tile = ComposerFillView(fill: content.isVisual ? .tileFill : content.kind.tile, radius: content.isVisual ? 10 : 6)
        super.init(fill: .cardBackground, radius: 10, edge: .hairline)
        layer?.masksToBounds = false
        if content.isVisual {
            addSubview(tile)
            glyph.image = FabricSymbol.image(SymbolUse(content.isVideo ? .videoFill : .photoFill, 20))
            glyph.contentTintColor = FabricColor.color(.metaText)
            addSubview(glyph)
            picture.imageScaling = .scaleProportionallyUpOrDown
            picture.wantsLayer = true
            picture.layer?.cornerRadius = 10
            picture.layer?.masksToBounds = true
            picture.layer?.contentsGravity = .resizeAspectFill
            addSubview(picture)
            if content.isVideo {
                playGlyph.image = FabricSymbol.image(SymbolUse(.playFill, 7))
                playGlyph.contentTintColor = FabricColor.color(.onPrimary)
                length.font = FabricFont.font(size: 10, weight: .bold, design: .standard)
                length.textColor = FabricColor.color(.onPrimary)
                lengthBadge.addSubview(playGlyph)
                lengthBadge.addSubview(length)
                addSubview(lengthBadge)
            }
            showImage(image)
        } else {
            picture.image = FabricSymbol.image(SymbolUse(.doc, 17))
            picture.contentTintColor = FabricColor.color(.onPrimary)
            picture.imageScaling = .scaleNone
            addSubview(tile)
            addSubview(picture)
            name.stringValue = content.name
            name.font = FabricFont.font(size: 15, weight: .bold, design: .standard)
            name.textColor = FabricColor.color(.bodyText)
            name.lineBreakMode = .byTruncatingMiddle
            detail.stringValue = content.detail
            detail.font = FabricFont.font(size: 13, weight: .regular, design: .standard)
            detail.textColor = FabricColor.color(.metaText)
            detail.lineBreakMode = .byTruncatingTail
            addSubview(name)
            addSubview(detail)
        }
        _ = removeControl
        remove.focusChanged = { [weak self] focused in
            self?.removeControl.focusChanged(focused)
        }
        addSubview(remove)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(content.spoken)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The thumbnail shown, once read.
    package var thumbnail: NSImage? {
        content.isVisual ? picture.image : nil
    }

    /// Whether the photo or video glyph stands in for a thumbnail not read.
    package var showsGlyph: Bool {
        content.isVisual && !glyph.isHidden
    }

    /// Whether the video's length shows over its frame.
    package var showsLength: Bool {
        content.isVideo && !lengthBadge.isHidden
    }

    /// Shows `image` as a visual chip's thumbnail; `nil` keeps the glyph.
    package func showImage(_ image: NSImage?) {
        guard content.isVisual else {
            return
        }
        picture.image = image
        picture.isHidden = image == nil
        glyph.isHidden = image != nil
        tile.isHidden = image != nil
        refreshBadge()
    }

    /// Shows a video's length, `seconds` long, over its frame as Slack writes it ("1:32"); `nil` shows none.
    package func showLength(_ seconds: Double?) {
        guard content.isVideo else {
            return
        }
        length.stringValue = seconds.map(Self.lengthText) ?? ""
        refreshBadge()
        needsLayout = true
    }

    /// The badge shows over a frame whose length is known.
    private func refreshBadge() {
        lengthBadge.isHidden = picture.isHidden || length.stringValue.isEmpty
    }

    /// "1:32", or "1:02:05" past an hour.
    nonisolated package static func lengthText(_ seconds: Double) -> String {
        ClockText.text(wholeSeconds: Int64(max(seconds, 0).rounded()))
    }

    /// The tile 13 pt in with the name and type after it, or the thumbnail (or its glyph) filling the chip with a
    /// video's length at its bottom leading corner; the remove button over the top trailing corner.
    override package func layout() {
        super.layout()
        if content.isVisual {
            picture.frame = bounds
            tile.frame = bounds
            glyph.frame = CGRect(x: (bounds.width - 24) / 2, y: (bounds.height - 24) / 2, width: 24, height: 24)
            let text = (length.stringValue as NSString).size(withAttributes: [.font: length.font as Any]).width.rounded(.up)
            let badge = CGSize(width: 4 + 7 + 3 + text + 6, height: 16)
            lengthBadge.frame = CGRect(x: 4, y: bounds.height - 4 - badge.height, width: badge.width, height: badge.height)
            playGlyph.frame = CGRect(x: 4, y: 4, width: 7, height: 8)
            length.frame = CGRect(x: 4 + 7 + 3 - 2, y: 1, width: text + 4, height: 14)
        } else {
            let side = Self.tileSide
            tile.frame = CGRect(x: Self.tileLeading, y: (bounds.height - side) / 2, width: side, height: side)
            picture.frame = tile.frame
            let leading = tile.frame.maxX + 12
            name.frame = CGRect(x: leading - 2, y: 10, width: max(bounds.width - leading - 10, 0), height: 20)
            detail.frame = CGRect(x: leading - 2, y: 32, width: max(bounds.width - leading - 10, 0), height: 17)
        }
        removeControl.layout(in: bounds)
    }

    /// Keeps the parent reference supplied by the view hierarchy.
    override package func viewWillMove(toSuperview newSuperview: NSView?) {
        super.viewWillMove(toSuperview: newSuperview)
        hitHost = newSuperview
    }

    /// Gives the visible overhang its native target before the view tests its own bounds.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        let pointInChip = convert(point, from: hitHost)
        return removeControl.hitTest(pointInChip) ?? super.hitTest(point)
    }

    /// Tracks the chip and the visible button's top and trailing overhangs.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        removeControl.installTracking(on: self)
    }

    /// The pointer entered the tracking area.
    override package func mouseEntered(with event: NSEvent) {
        followPointer(event)
    }

    /// The pointer can move through either overhang before it leaves the tracking rectangle.
    override package func mouseMoved(with event: NSEvent) {
        followPointer(event)
    }

    /// Focus can still hold the button visible after the pointer leaves.
    override package func mouseExited(with event: NSEvent) {
        removeControl.pointerLeft()
    }

    /// Recheck the window hit so scrolling or a view in front cannot reveal an occluded button.
    private func followPointer(_ event: NSEvent) {
        let location = event.locationInWindow
        removeControl.followPointer(at: convert(location, from: nil), inside: bounds, isReachable: receivesClick(at: location))
    }
}
