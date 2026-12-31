public import AppKit

/// Theme and symbol inputs of a C56 attachment chip.
package struct ComposerAttachmentChipStyle {
    /// Chip, outline, tile and duration badge roles.
    package let colours: (body: NSColor, edge: NSColor, tile: NSColor, badge: NSColor)
    /// Name, type and inverse symbol colours.
    package let ink: (title: NSColor, detail: NSColor, inverse: NSColor)
    /// File title, file type and video duration typography.
    package let fonts: (title: NSFont, detail: NSFont, duration: NSFont)
    /// File, unloaded thumbnail, and play glyphs.
    package let glyphs: (document: NSImage?, fallback: NSImage?, play: NSImage?)
    /// Remove's disc, the shade over a picture while Remove shows, the ring inside a picture's edge, and a file chip's
    /// outline while Remove shows.
    package let hover: (removeDisc: NSColor, dim: NSColor, ring: NSColor, edge: NSColor)

    /// Resolves the chip's roles with the caller's current theme.
    package init(
        colours: (NSColor, NSColor, NSColor, NSColor), ink: (NSColor, NSColor, NSColor), fonts: (NSFont, NSFont, NSFont),
        glyphs: (NSImage?, NSImage?, NSImage?), hover: (NSColor, NSColor, NSColor, NSColor)
    ) {
        self.colours = colours
        self.ink = ink
        self.fonts = fonts
        self.glyphs = glyphs
        self.hover = hover
    }
}

/// The short and full copies of a server's attachment size refusal.
package struct ComposerAttachmentSizeWarning: Equatable {
    /// The formatted limit displayed in the chip.
    package let limit: String
    /// The complete refusal read by VoiceOver and on pointer dwell.
    package let explanation: String

    /// Supplies the visible limit and its explanation together.
    package init(limit: String, explanation: String) {
        self.limit = limit
        self.explanation = explanation
    }
}

/// The file, photo and video attachment faces share one measured chip and native Remove control.
open class ComposerAttachmentChip: ComposerSurfacePlate {
    /// Whether the preview area displays a thumbnail.
    private let visual: Bool
    /// Whether the preview supports a video duration.
    private let video: Bool
    /// The file chip's document tile.
    private let picture = NSImageView()
    /// The loaded photo or video frame, cropped to fill the square chip as Slack does; an image view would letterbox it.
    private let preview = NSView()
    /// The image `preview` shows.
    private var shownImage: NSImage?
    /// The fallback symbol while the media preview waits.
    private let glyph = NSImageView()
    /// The duration badge over a video.
    package let lengthBadge: ComposerSurfacePlate
    /// The play mark next to the duration.
    private let play = NSImageView()
    /// The displayed duration.
    package let length = NSTextField(labelWithString: "")
    /// The tile on a file chip or unloaded visual chip.
    package let tile: ComposerSurfacePlate
    /// File rows can use spare space in their wrapping row without changing the order.
    let desiredWidth: CGFloat
    private let fileName: String
    package var distinguishingName: String? {
        didSet { if oldValue != distinguishingName { needsLayout = true } }
    }
    /// The file name.
    package let name: NSTextField
    /// The ordinary file detail, restored after the warning clears.
    private var fileDetail: String
    /// The ordinary detail color.
    private let detailInk: NSColor
    /// The thumbnail's badge when it shows the size limit.
    private let limitBadge: ComposerSurfacePlate?
    /// The file kind or the refused file's server limit.
    package let detail = NSTextField(labelWithString: "")
    /// The native Remove action stays in the key loop.
    package let remove: IconButtonView
    /// Owns the whole hit target and tracks visibility across the chip's edges.
    private let removeControl: AttachmentRemoveControl
    /// Remove's dark disc, which cuts into the chip's corner.
    private let removeDisc: ComposerSurfacePlate
    /// The shade over a picture while Remove shows.
    private let dim: ComposerSurfacePlate
    /// The ring inside a shown picture's edge, which the shade covers too, as Slack's.
    private let ring: ComposerSurfacePlate
    /// The existing explanatory colour used when the known limit refuses this file.
    private var failureInk: NSColor?
    /// The reason read by VoiceOver and on pointer dwell.
    private var failure: ComposerAttachmentSizeWarning?
    /// Whether Remove shows, which darkens a file chip's outline.
    private var revealed = false

    /// Builds either the file details or the thumbnail and its fallback.
    package init(
        name: String, detail: String, spoken: String, visual: Bool, video: Bool, image: NSImage?, remove: IconButtonView, style: ComposerAttachmentChipStyle
    ) {
        self.visual = visual
        self.video = video
        fileName = name
        // Ask the control that will draw the title. Measuring the string alone
        // can truncate the middle of a filename even with room to spare.
        let title = NSTextField(labelWithString: visual ? "" : name)
        title.font = style.fonts.title
        title.lineBreakMode = .byTruncatingMiddle
        self.name = title
        desiredWidth = visual ? ComposerAttachmentMetrics.height : ceil(title.fittingSize.width) + ComposerAttachmentMetrics.tileLeading
            + ComposerAttachmentMetrics.tileSide + ComposerAttachmentMetrics.labelGap + ComposerAttachmentMetrics.labelTrailing
        self.remove = remove
        fileDetail = detail
        detailInk = style.ink.detail
        limitBadge = visual ? ComposerSurfacePlate(radius: ComposerAttachmentMetrics.badgeRadius) { (style.colours.body, nil) } : nil
        removeDisc = ComposerSurfacePlate(radius: ComposerAttachmentMetrics.removeSide / 2) { (style.hover.removeDisc, nil) }
        removeControl = AttachmentRemoveControl(button: remove, disc: removeDisc)
        let radius = visual ? ComposerAttachmentMetrics.thumbnailRadius : ComposerAttachmentMetrics.radius
        dim = ComposerSurfacePlate(radius: radius) { (style.hover.dim, nil) }
        ring = ComposerSurfacePlate(radius: radius) { (nil, style.hover.ring) }
        tile = ComposerSurfacePlate(radius: visual ? radius : ComposerAttachmentMetrics.tileRadius) { (style.colours.tile, nil) }
        lengthBadge = ComposerSurfacePlate(radius: ComposerAttachmentMetrics.badgeRadius) { (style.colours.badge, nil) }
        super.init(radius: radius) { (style.colours.body, style.colours.edge) }
        colours = { [weak self] in
            // A shown picture carries its own ring instead.
            let rest = self?.revealed == true ? style.hover.edge : style.colours.edge
            let edge = self?.thumbnail == nil ? rest : nil
            return (style.colours.body, self?.failure == nil ? edge : self?.failureInk ?? style.colours.edge)
        }
        addSubview(tile)
        if visual {
            glyph.image = style.glyphs.fallback
            glyph.contentTintColor = style.ink.detail
            addSubview(glyph)
            preview.wantsLayer = true
            preview.layer?.cornerRadius = radius
            preview.layer?.masksToBounds = true
            preview.layer?.contentsGravity = .resizeAspectFill
            addSubview(preview)
            if video {
                play.image = style.glyphs.play
                play.contentTintColor = style.ink.inverse
                length.font = style.fonts.duration
                length.textColor = style.ink.inverse
                lengthBadge.addSubview(play)
                lengthBadge.addSubview(length)
                addSubview(lengthBadge)
            }
            if let limitBadge {
                self.detail.font = style.fonts.duration
                self.detail.alignment = .center
                self.detail.lineBreakMode = .byTruncatingTail
                limitBadge.isHidden = true
                limitBadge.addSubview(self.detail)
                addSubview(limitBadge)
            }
            showImage(image)
        } else {
            picture.image = style.glyphs.document
            picture.contentTintColor = style.ink.inverse
            picture.imageScaling = .scaleNone
            addSubview(picture)
            self.name.textColor = style.ink.title
            self.detail.stringValue = detail
            self.detail.font = style.fonts.detail
            self.detail.textColor = style.ink.detail
            self.detail.lineBreakMode = .byTruncatingTail
            addSubview(self.name)
            addSubview(self.detail)
        }
        remove.focusChanged = { [weak self] focused in
            guard let self else { return }
            self.removeControl.focusChanged(focused)
            if focused { (self.enclosingScrollView as? ComposerAttachmentBand)?.reveal(self) }
        }
        removeControl.overlay.follow = { [weak self] event in self?.followPointer(event) }
        if visual {
            addSubview(ring)
            dim.isHidden = true
            addSubview(dim)
        }
        removeControl.revealed = { [weak self] shown in
            guard let self else { return }
            revealed = shown
            dim.isHidden = !shown || !visual
            needsDisplay = true
        }

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(spoken)
    }

    /// AppKit exposes the button's cell to VoiceOver. Listing the view instead gives
    /// external clients an unknown element with no press action.
    override public func accessibilityChildren() -> [Any]? {
        guard remove.isEnabled else { return super.accessibilityChildren() }
        let action: any NSAccessibilityProtocol = remove.cell ?? remove
        action.setAccessibilityParent(self)
        return (super.accessibilityChildren() ?? []) + [action]
    }

    /// Uses the application's warning role for a refused chip.
    package func setFailureInk(_ colour: NSColor) {
        failureInk = colour
        if failure != nil { detail.textColor = colour }
        needsDisplay = true
    }

    /// Keep a warning visible even if another file just gave this row a folder label.
    package func showFileDetail(_ text: String) {
        guard !visual, fileDetail != text else { return }
        fileDetail = text
        if failure == nil { detail.stringValue = text }
    }

    /// Shows the limit in the chip and keeps its existing Remove target available.
    package func showFailure(_ warning: ComposerAttachmentSizeWarning?) {
        guard failure != warning else { return }
        failure = warning
        detail.stringValue = warning?.limit ?? fileDetail
        detail.textColor = warning == nil ? detailInk : failureInk ?? detailInk
        limitBadge?.isHidden = warning == nil
        toolTip = warning?.explanation
        setAccessibilityHelp(warning?.explanation)
        refreshBadge()
        needsLayout = true
        needsDisplay = true
    }

    /// The displayed image, once a preview is ready.
    package var thumbnail: NSImage? { visual ? shownImage : nil }

    /// Whether the media has a fallback while awaiting its thumbnail.
    package var showsGlyph: Bool { visual && !glyph.isHidden }

    /// The duration is only shown over a loaded video frame.
    package var showsLength: Bool { video && !lengthBadge.isHidden }

    /// Replaces the fallback with the original's preview.
    package func showImage(_ image: NSImage?) {
        guard visual else { return }
        shownImage = image
        preview.layer?.contents = image
        preview.isHidden = image == nil
        ring.isHidden = image == nil
        needsDisplay = true
        glyph.isHidden = image != nil
        tile.isHidden = image != nil
        refreshBadge()
    }

    /// Sets the already formatted duration when video metadata becomes available.
    package func showDuration(_ text: String?) {
        guard video else { return }
        length.stringValue = text ?? ""
        refreshBadge()
        needsLayout = true
    }

    /// Waits for both the video frame and its elapsed time.
    private func refreshBadge() {
        lengthBadge.isHidden = preview.isHidden || length.stringValue.isEmpty || failure != nil
    }

    /// Shares the same target and label layout at every chip size.
    override public func layout() {
        super.layout()
        if visual {
            layoutThumbnail()
        } else {
            layoutFile()
        }
    }

    /// Remove and its disc, which the band mounts over the chip's top trailing corner (`removeFrame`).
    package var removeOverlay: NSView { removeControl.overlay }

    /// Where `removeOverlay` goes, in the chip's coordinates.
    package var removeFrame: CGRect { AttachmentRemoveControl.frame(in: bounds, visual: visual) }

    /// Takes Remove away with the chip.
    override public func viewWillMove(toSuperview newSuperview: NSView?) {
        super.viewWillMove(toSuperview: newSuperview)
        if newSuperview == nil { removeControl.overlay.removeFromSuperview() }
    }

    /// Fits the fallback and video badge within the thumbnail.
    private func layoutThumbnail() {
        preview.frame = bounds
        tile.frame = bounds
        ring.frame = bounds
        dim.frame = bounds
        let slot = ComposerAttachmentMetrics.visualGlyphSlot
        glyph.frame = CGRect(x: (bounds.width - slot) / 2, y: (bounds.height - slot) / 2, width: slot, height: slot)
        layoutLimit()
        guard video else { return }
        let inset = ComposerAttachmentMetrics.badgeInset
        let icon = ComposerAttachmentMetrics.badgeGlyphSide
        let height = ComposerAttachmentMetrics.badgeHeight
        let labelInset = ComposerFieldMetrics.placeholderInset
        let textWidth = (length.stringValue as NSString).size(withAttributes: [.font: length.font as Any]).width.rounded(.up)
        let textStart = inset + icon + ComposerAttachmentMetrics.badgeGap
        let width = textStart + textWidth + ComposerAttachmentMetrics.badgeTrailing
        lengthBadge.frame = CGRect(x: inset, y: bounds.height - inset - height, width: width, height: height)
        play.frame = CGRect(x: inset, y: inset, width: icon, height: ComposerAttachmentMetrics.badgeGlyphHeight)
        length.frame = CGRect(
            x: textStart - labelInset, y: ComposerAttachmentMetrics.badgeTextTop,
            width: textWidth + 2 * labelInset, height: ComposerAttachmentMetrics.badgeTextHeight)
    }

    /// Fits the size limit in the same bottom slot as a video's ordinary duration.
    private func layoutLimit() {
        guard let limitBadge, !limitBadge.isHidden else { return }
        let inset = ComposerAttachmentMetrics.badgeInset
        let height = ComposerAttachmentMetrics.badgeHeight
        let width = min(detail.fittingSize.width + 2 * inset, max(bounds.width - 2 * inset, 0))
        limitBadge.frame = CGRect(x: inset, y: bounds.height - inset - height, width: width, height: height)
        detail.frame = CGRect(x: 0, y: ComposerAttachmentMetrics.badgeTextTop, width: width, height: ComposerAttachmentMetrics.badgeTextHeight)
    }

    /// Measures the icon and two lines of file detail.
    private func layoutFile() {
        let side = ComposerAttachmentMetrics.tileSide
        tile.frame = CGRect(x: ComposerAttachmentMetrics.tileLeading, y: (bounds.height - side) / 2, width: side, height: side)
        picture.frame = tile.frame
        let leading = tile.frame.maxX + ComposerAttachmentMetrics.labelGap
        let labelX = leading - ComposerFieldMetrics.placeholderInset
        let width = max(bounds.width - leading - ComposerAttachmentMetrics.labelTrailing, 0)
        // The overhanging button ends above the title's ink. Give both lines
        // the full text column even when the pointer is over the file.
        let title = bounds.width >= desiredWidth ? fileName : distinguishingName ?? fileName
        if name.stringValue != title {
            name.stringValue = title
            name.setAccessibilityLabel(fileName)
        }
        name.frame = CGRect(x: labelX, y: ComposerAttachmentMetrics.titleTop, width: width, height: ComposerAttachmentMetrics.titleHeight)
        detail.frame = CGRect(x: labelX, y: ComposerAttachmentMetrics.typeTop, width: width, height: ComposerAttachmentMetrics.typeHeight)
    }

    /// Tracks the chip and its Remove control.
    override public func updateTrackingAreas() {
        super.updateTrackingAreas()
        removeControl.installTracking(on: self)
    }

    /// AppKit's top-level hit test decides if the pointer can reach this chip through the clip view.
    package var receivesPointer: (CGPoint) -> Bool = { _ in true }

    /// When the preceding chip disappears the pointer can remain still over the
    /// same Remove position. Its overhang is clickable only while revealed.
    package func followRemoval(at location: CGPoint) {
        guard removeFrame.contains(convert(location, from: nil)) else { return }
        removeControl.setHovered(true)
        if !receivesPointer(location) { removeControl.setHovered(false) }
    }

    /// Begins tracking from the chip's body.
    override public func mouseEntered(with event: NSEvent) { followPointer(event) }

    /// Follows the pointer across the chip and its visible button.
    override public func mouseMoved(with event: NSEvent) { followPointer(event) }

    /// Drops hover after the pointer leaves both rectangles.
    override public func mouseExited(with event: NSEvent) { followPointer(event) }

    /// Converts the pointer event to the attachment chip's coordinates once.
    private func followPointer(_ event: NSEvent) {
        let location = event.locationInWindow
        let point = convert(location, from: nil)
        let inside = bounds.contains(point) || (removeOverlay.alphaValue > 0 && removeFrame.contains(point))
        removeControl.setHovered(inside && receivesPointer(location))
    }
}
