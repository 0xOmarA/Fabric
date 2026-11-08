package import AppKit
internal import FabricStrings

/// What an attachment chip shows (DESIGN.md 3.11.8): a file's tile, name and "PDF · 2.4 MB", or an image's thumbnail.
nonisolated package struct ComposerChipContent: Sendable, Equatable {
    /// The file's name, or "Pasted image".
    package let name: String
    /// The kind and size: "PDF · 2.4 MB".
    package let detail: String
    /// Whether the chip is an image or video thumbnail (60 x 60) rather than a file tile (232 x 60).
    package let isVisual: Bool

    /// A chip from its parts.
    package init(name: String, detail: String, isVisual: Bool) {
        self.name = name
        self.detail = detail
        self.isVisual = isVisual
    }

    /// The chip of `attachment`, its size read with `size` (the file's byte count, if known).
    package init(attachment: ComposerAttachment, size: (URL) -> Int64?) {
        switch attachment {
        case .file(let url):
            let kind = url.pathExtension.uppercased()
            let bytes = size(url).map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
            self.init(
                name: url.lastPathComponent, detail: [kind, bytes].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
                isVisual: Self.isVisual(url))
        case .image(let data, _):
            self.init(name: L10n.composerPastedImage(), detail: ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file), isVisual: true)
        }
    }

    /// The extensions of the photos and videos a chip shows as a thumbnail, and Photos… offers.
    package static let visualExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "heif", "webp", "tif", "tiff", "bmp", "mov", "mp4", "m4v"]

    /// Whether `url` names a photo or a video.
    package static func isVisual(_ url: URL) -> Bool {
        visualExtensions.contains(url.pathExtension.lowercased())
    }

    /// The chip's size.
    package var size: CGSize {
        isVisual ? CGSize(width: ComposerLayout.chipHeight, height: ComposerLayout.chipHeight) : CGSize(width: 232, height: ComposerLayout.chipHeight)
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

/// One attachment chip (DESIGN.md 3.11.8): `card` fill with a 1 pt `hairline` edge at radius 10; a file shows its tile,
/// its name in 13 pt Semibold `body` cut in the middle and its kind and size in 12 pt `metaText`; an image shows its
/// thumbnail aspect-filled. The remove button shows on hover.
package final class ComposerChipView: ComposerFillView {
    /// What the chip shows.
    package let content: ComposerChipContent
    /// The file tile or thumbnail.
    private let picture = NSImageView()
    /// The tile's disc behind a file's symbol.
    private let tile = ComposerFillView(fill: .tileFill, radius: 8)
    /// The name.
    private let name = NSTextField(labelWithString: "")
    /// The kind and size.
    private let detail = NSTextField(labelWithString: "")
    /// The remove button.
    package let remove = ComposerSymbolButton(symbol: SymbolUse(.xmarkCircleFill, 20), tint: .glassSecondary, label: L10n.composerRemoveAttachment())
    /// The pointer's tracking.
    private var tracking: NSTrackingArea?

    /// A chip for `content`, showing `image` as its thumbnail when it is visual.
    package init(content: ComposerChipContent, image: NSImage?) {
        self.content = content
        super.init(fill: .cardBackground, radius: 10, edge: .hairline)
        layer?.masksToBounds = false
        if content.isVisual {
            picture.image = image
            picture.imageScaling = .scaleProportionallyUpOrDown
            picture.wantsLayer = true
            picture.layer?.cornerRadius = 10
            picture.layer?.masksToBounds = true
            picture.layer?.contentsGravity = .resizeAspectFill
            addSubview(picture)
        } else {
            picture.image = FabricSymbol.image(SymbolUse(.doc, 17))
            picture.contentTintColor = FabricColor.color(.metaText)
            addSubview(tile)
            addSubview(picture)
            name.stringValue = content.name
            name.font = FabricFont.font(size: 13, weight: .semibold, design: .standard)
            name.textColor = FabricColor.color(.bodyText)
            name.lineBreakMode = .byTruncatingMiddle
            detail.stringValue = content.detail
            detail.font = FabricFont.font(size: 12, weight: .regular, design: .standard)
            detail.textColor = FabricColor.color(.metaText)
            detail.lineBreakMode = .byTruncatingTail
            addSubview(name)
            addSubview(detail)
        }
        remove.isHidden = true
        addSubview(remove)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel([content.name, content.detail].filter { !$0.isEmpty }.joined(separator: ", "))
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The tile 12 pt in with the name and detail after it, or the thumbnail filling the chip; the remove button over
    /// the top trailing corner.
    override package func layout() {
        super.layout()
        if content.isVisual {
            picture.frame = bounds
        } else {
            tile.frame = CGRect(x: 12, y: (bounds.height - 32) / 2, width: 32, height: 32)
            picture.frame = tile.frame.insetBy(dx: 6, dy: 6)
            let leading = tile.frame.maxX + 10
            name.frame = CGRect(x: leading, y: 12, width: max(bounds.width - leading - 12, 0), height: 18)
            detail.frame = CGRect(x: leading, y: 31, width: max(bounds.width - leading - 12, 0), height: 16)
        }
        remove.frame = CGRect(x: bounds.width - 14, y: -6, width: 20, height: 20)
    }

    /// Tracks the pointer for the remove button.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The remove button shows on hover.
    override package func mouseEntered(with event: NSEvent) {
        remove.isHidden = false
    }

    /// And hides when the pointer leaves.
    override package func mouseExited(with event: NSEvent) {
        remove.isHidden = true
    }
}
