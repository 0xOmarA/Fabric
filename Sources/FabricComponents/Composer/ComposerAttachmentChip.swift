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

    /// Resolves the chip's roles with the caller's current theme.
    package init(
        colours: (NSColor, NSColor, NSColor, NSColor), ink: (NSColor, NSColor, NSColor), fonts: (NSFont, NSFont, NSFont),
        glyphs: (NSImage?, NSImage?, NSImage?)
    ) {
        self.colours = colours
        self.ink = ink
        self.fonts = fonts
        self.glyphs = glyphs
    }
}

/// The file, photo and video attachment faces share one measured chip and native Remove control.
open class ComposerAttachmentChip: ComposerSurfacePlate {
    /// Whether the preview area displays a thumbnail.
    private let visual: Bool
    /// Whether the preview supports a video duration.
    private let video: Bool
    /// The file tile or loaded preview.
    private let picture = NSImageView()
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
    /// The file name.
    package let name = NSTextField(labelWithString: "")
    /// The file kind.
    package let detail = NSTextField(labelWithString: "")
    /// The native Remove action stays in the key loop.
    package let remove: ComposerIconAction
    /// Owns the whole hit target and tracks visibility across the chip's edges.
    private let removeControl: AttachmentRemoveControl
    /// The view whose coordinates AppKit supplies during hit testing.
    private weak var hitHost: NSView?
    /// The existing explanatory colour used when the known limit refuses this file.
    private var failureInk: NSColor?
    /// The reason read by VoiceOver and on pointer dwell.
    private var failure: String?

    /// Builds either the file details or the thumbnail and its fallback.
    package init(
        name: String, detail: String, spoken: String, visual: Bool, video: Bool, image: NSImage?, remove: ComposerIconAction, style: ComposerAttachmentChipStyle
    ) {
        self.visual = visual
        self.video = video
        self.remove = remove
        removeControl = AttachmentRemoveControl(button: remove)
        tile = ComposerSurfacePlate(radius: visual ? ComposerAttachmentMetrics.radius : ComposerAttachmentMetrics.tileRadius) { (style.colours.tile, nil) }
        lengthBadge = ComposerSurfacePlate(radius: ComposerAttachmentMetrics.badgeRadius) { (style.colours.badge, nil) }
        super.init(radius: ComposerAttachmentMetrics.radius) { (style.colours.body, style.colours.edge) }
        colours = { [weak self] in
            (style.colours.body, self?.failure == nil ? style.colours.edge : self?.failureInk ?? style.colours.edge)
        }
        layer?.masksToBounds = false
        addSubview(tile)
        if visual {
            glyph.image = style.glyphs.fallback
            glyph.contentTintColor = style.ink.detail
            addSubview(glyph)
            picture.imageScaling = .scaleProportionallyUpOrDown
            picture.wantsLayer = true
            picture.layer?.cornerRadius = ComposerAttachmentMetrics.radius
            picture.layer?.masksToBounds = true
            picture.layer?.contentsGravity = .resizeAspectFill
            addSubview(picture)
            if video {
                play.image = style.glyphs.play
                play.contentTintColor = style.ink.inverse
                length.font = style.fonts.duration
                length.textColor = style.ink.inverse
                lengthBadge.addSubview(play)
                lengthBadge.addSubview(length)
                addSubview(lengthBadge)
            }
            showImage(image)
        } else {
            picture.image = style.glyphs.document
            picture.contentTintColor = style.ink.inverse
            picture.imageScaling = .scaleNone
            addSubview(picture)
            self.name.stringValue = name
            self.name.font = style.fonts.title
            self.name.textColor = style.ink.title
            self.name.lineBreakMode = .byTruncatingMiddle
            self.detail.stringValue = detail
            self.detail.font = style.fonts.detail
            self.detail.textColor = style.ink.detail
            self.detail.lineBreakMode = .byTruncatingTail
            addSubview(self.name)
            addSubview(self.detail)
        }
        remove.focusChanged = { [weak self] focused in
            self?.removeControl.focusChanged(focused)
        }
        addSubview(remove)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(spoken)
    }

    /// Chips are created with draft attachment facts.
    public required init?(coder: NSCoder) { nil }

    /// Uses the application's warning role for a refused chip.
    package func setFailureInk(_ colour: NSColor) {
        failureInk = colour
        needsDisplay = true
    }

    /// Labels a refused chip and shows its warning edge while leaving Remove available.
    package func showFailure(_ reason: String?) {
        guard failure != reason else { return }
        failure = reason
        toolTip = reason
        setAccessibilityHelp(reason)
        needsDisplay = true
    }

    /// The displayed image, once a preview is ready.
    package var thumbnail: NSImage? { visual ? picture.image : nil }

    /// Whether the media has a fallback while awaiting its thumbnail.
    package var showsGlyph: Bool { visual && !glyph.isHidden }

    /// The duration is only shown over a loaded video frame.
    package var showsLength: Bool { video && !lengthBadge.isHidden }

    /// Replaces the fallback with the original's preview.
    package func showImage(_ image: NSImage?) {
        guard visual else { return }
        picture.image = image
        picture.isHidden = image == nil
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
        lengthBadge.isHidden = picture.isHidden || length.stringValue.isEmpty
    }

    /// Shares the same target and label layout at every chip size.
    override public func layout() {
        super.layout()
        if visual {
            layoutThumbnail()
        } else {
            layoutFile()
        }
        removeControl.layout(in: bounds)
    }

    /// Fits the fallback and video badge within the thumbnail.
    private func layoutThumbnail() {
        picture.frame = bounds
        tile.frame = bounds
        let slot = ComposerAttachmentMetrics.visualGlyphSlot
        glyph.frame = CGRect(x: (bounds.width - slot) / 2, y: (bounds.height - slot) / 2, width: slot, height: slot)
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

    /// Measures the icon and two lines of file detail.
    private func layoutFile() {
        let side = ComposerAttachmentMetrics.tileSide
        tile.frame = CGRect(x: ComposerAttachmentMetrics.tileLeading, y: (bounds.height - side) / 2, width: side, height: side)
        picture.frame = tile.frame
        let leading = tile.frame.maxX + ComposerAttachmentMetrics.labelGap
        let labelX = leading - ComposerFieldMetrics.placeholderInset
        let width = max(bounds.width - leading - ComposerAttachmentMetrics.labelTrailing, 0)
        name.frame = CGRect(x: labelX, y: ComposerAttachmentMetrics.titleTop, width: width, height: ComposerAttachmentMetrics.titleHeight)
        detail.frame = CGRect(x: labelX, y: ComposerAttachmentMetrics.typeTop, width: width, height: ComposerAttachmentMetrics.typeHeight)
    }

    /// Keeps the safe parent reference supplied by AppKit.
    override public func viewWillMove(toSuperview newSuperview: NSView?) {
        super.viewWillMove(toSuperview: newSuperview)
        hitHost = newSuperview
    }

    /// Offers the visible Remove overhang before AppKit tests the chip bounds.
    override public func hitTest(_ point: NSPoint) -> NSView? {
        removeControl.hitTest(convert(point, from: hitHost)) ?? super.hitTest(point)
    }

    /// Tracks both overhangs as part of the chip's native control.
    override public func updateTrackingAreas() {
        super.updateTrackingAreas()
        removeControl.installTracking(on: self)
    }

    /// AppKit's top-level hit test decides if the pointer can reach this chip through the clip view.
    package var receivesPointer: (CGPoint) -> Bool = { _ in true }

    /// Begins tracking from the chip's body.
    override public func mouseEntered(with event: NSEvent) { followPointer(event) }

    /// Follows the pointer across the chip and its visible button.
    override public func mouseMoved(with event: NSEvent) { followPointer(event) }

    /// Drops hover after the pointer leaves both rectangles.
    override public func mouseExited(with event: NSEvent) { removeControl.pointerLeft() }

    /// Converts the pointer event to the attachment chip's coordinates once.
    private func followPointer(_ event: NSEvent) {
        let location = event.locationInWindow
        removeControl.followPointer(at: convert(location, from: nil), inside: bounds, isReachable: receivesPointer(location))
    }
}
