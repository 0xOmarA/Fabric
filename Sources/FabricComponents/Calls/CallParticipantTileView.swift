public import AppKit

/// One participant's tile of the call window's stage, as Slack's huddle tiles (`huddles/013`, `huddles/037`): the
/// picture (the camera or the shared screen, aspect fill) over the person's avatar, which fills the tile while no
/// picture shows; a dark name pill at the bottom leading corner of a large tile; while the call still rings for the
/// peer, Slack's invited look: a grey veil over the picture or avatar and the lilac paper plane badge flush in the top
/// leading corner.
open class CallParticipantTileView: ProgrammaticView {
    /// Whose tile it is.
    package enum Role: Equatable {
        /// This side.
        case me
        /// The other side.
        case peer
        /// This side's shared content.
        case share
    }

    /// Whose tile it is.
    package let role: Role
    package let pill = NSView()
    package let pillWords = NSTextField(labelWithString: "")
    /// The pill's muted microphone glyph.
    private let pillGlyph = NSImageView()
    /// The invited badge: Slack's lilac square flush in the tile's top leading corner, only its bottom trailing corner
    /// rounded (`huddles/037`); the tile's own corner rounds its top leading one.
    package let badge: CountBadgeView
    /// The passive paper plane shown while the peer is invited.
    private let invitationGlyph: CountBadgeGlyph?
    /// The grey veil over an invited peer's picture or avatar, under the badge, as Slack dims the tile of a person the
    /// call still rings for.
    package let invitedDim = NSView()
    /// The picture supplied by the common avatar renderer at the current tile size.
    private var avatar: NSView?
    /// Whether the mini stage has reserved a byline below this participant's portrait.
    package var compactIdentity = false {
        didSet {
            if compactIdentity != oldValue {
                paint()
                needsLayout = true
            }
        }
    }
    /// A fresh caption height when a held call leaves the camera off.
    package var heldCaptionHeight: CGFloat = 0 {
        didSet { if heldCaptionHeight != oldValue { needsLayout = true } }
    }
    /// The held caption's top edge in the peer tile's coordinates.
    package var heldCaptionTop: CGFloat {
        portraitFrame.minY - CallVisualMetrics.heldPortraitGap
    }

    /// The point size of the current portrait.
    private var avatarSide: CGFloat?
    /// Rebuilds a portrait at a changed tile size or changed identity.
    private var portrait: (CGFloat) -> NSView? = { _ in nil }
    /// Resolves the current tile, name and invited-state palette.
    private let colours: (NSAppearance) -> CallParticipantColours
    /// The picture view, when the picture is one.
    private var picture: NSView?
    /// The picture layer, when the picture is a camera preview.
    private var pictureLayer: CALayer?
    /// Whether the pill shows the muted microphone.
    private var muted = false

    package init(
        role: Role, nameFont: NSFont, muteGlyph: NSImage?, invitationGlyph: CountBadgeGlyph?,
        colours: @escaping (NSAppearance) -> CallParticipantColours
    ) {
        self.role = role
        self.colours = colours
        self.invitationGlyph = invitationGlyph
        badge = CountBadgeView(style: .hidden) {
            let roles = colours($0)
            return CountBadgeColours(fill: roles.badge, ink: roles.badgeInk)
        }
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        pill.wantsLayer = true
        pillWords.font = nameFont
        pillWords.lineBreakMode = .byTruncatingTail
        pillGlyph.imageScaling = .scaleNone
        pillGlyph.image = muteGlyph
        invitedDim.wantsLayer = true
        invitedDim.isHidden = true
        invitedDim.layer?.cornerCurve = .continuous
        invitedDim.layer?.masksToBounds = true
        invitedDim.addSubview(badge)
        [invitedDim, pill].forEach(addSubview)
        pill.addSubview(pillGlyph)
        pill.addSubview(pillWords)
        for view in [pillWords, pillGlyph, invitedDim] as [NSView] {
            view.setAccessibilityElement(false)
            (view as? NSControl)?.cell?.setAccessibilityElement(false)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        paint()
    }

    /// No help: the tooltip names the person for the pointer, and VoiceOver reads the name once, as the tile's label, not
    /// again as its help, as AppKit would read a view's tooltip.
    override public func accessibilityHelp() -> String? {
        nil
    }

    /// Shows the person `face` named `name`, the pill's muted glyph while `muted`, the invited badge while `invited`.
    package func show(name: String, muted: Bool, invited: Bool) {
        pillWords.stringValue = name
        // Keep long names available even when the caption has to truncate.
        toolTip = role == .share ? nil : name
        self.muted = muted
        pillGlyph.isHidden = !muted
        if badge.isHidden == invited {
            badge.show(style: invited ? .callInvitation : .hidden, glyph: invited ? invitationGlyph : nil)
        }
        invitedDim.isHidden = !invited
        needsLayout = true
    }

    /// Resets a portrait when the caller's identity or decoded image changes.
    package func showPortrait(_ portrait: @escaping (CGFloat) -> NSView?) {
        self.portrait = portrait
        avatar?.removeFromSuperview()
        avatar = nil
        avatarSide = nil
        needsLayout = true
    }

    /// Shows `view` as the tile's picture, aspect fill, over the avatar.
    package func show(picture view: NSView?) {
        guard view !== picture else {
            return
        }
        picture?.removeFromSuperview()
        picture = view
        if let view {
            view.removeFromSuperview()
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view, positioned: .below, relativeTo: invitedDim)
        }
    }

    /// Shows `preview` (a camera preview) as the tile's picture, aspect fill, over the avatar.
    package func show(layer preview: CALayer?) {
        guard preview !== pictureLayer else {
            return
        }
        pictureLayer?.removeFromSuperlayer()
        pictureLayer = preview
        if let preview, let layer {
            preview.frame = bounds
            preview.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            layer.insertSublayer(preview, above: avatar?.layer)
        }
    }

    /// Whether the picture shows: a picture view that is not hidden, or a camera preview.
    package var showsPicture: Bool {
        (picture.map { !$0.isHidden } ?? false) || pictureLayer != nil
    }

    /// Whether the tile draws its name pill: large tiles do, Slack's small ones do not.
    package var showsPill: Bool {
        !compactIdentity && bounds.width >= CallWindowMetrics.pillTile
    }

    /// When an avatar is visible above a hold caption, center the trimmed portrait and caption together.
    private var portraitFrame: CGRect {
        let hold = heldCaptionHeight > 0 ? heldCaptionHeight + CallVisualMetrics.heldPortraitGap : 0
        let reserved = compactIdentity ? CallVisualMetrics.compactIdentityHeight : hold
        let available = max(0, bounds.height - reserved)
        let limit = heldCaptionHeight > 0 ? CallWindowMetrics.avatar : bounds.width
        let side = min(available, bounds.width, limit)
        return CGRect(x: (bounds.midX - side / 2).rounded(), y: (bounds.midY - (side - reserved) / 2).rounded(), width: side, height: side)
    }

    /// Lays the avatar, the picture, the pill and the badge out.
    override public func layout() {
        super.layout()
        let tileSide = min(bounds.width, bounds.height)
        let portraitBox = portraitFrame
        let side = portraitBox.width
        // A small tile takes its avatar's radius, so no band of the tile's fill shows round the avatar's corners.
        let radius = tileSide >= CallWindowMetrics.pillTile ? CallWindowMetrics.tileRadius : PersonPictureTokens.radius(side: tileSide)
        layer?.cornerRadius = compactIdentity ? 0 : radius
        invitedDim.layer?.cornerRadius = compactIdentity ? PersonPictureTokens.radius(side: side) : 0
        if avatarSide != side, side > 0 {
            avatar?.removeFromSuperview()
            avatar = portrait(side)
            avatarSide = side
            if let avatar {
                addSubview(avatar, positioned: .below, relativeTo: picture ?? invitedDim)
            }
        }
        avatar?.frame = portraitBox
        // The picture covers the avatar while it shows; the avatar stands in for a camera that is off.
        avatar?.isHidden = showsPicture
        let mediaFrame = compactIdentity ? portraitBox : bounds
        picture?.frame = mediaFrame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pictureLayer?.frame = mediaFrame
        // Keep the rounding on the tile. The video surface can move to the
        // full stage, and the name below a compact portrait must stay unclipped.
        if compactIdentity, showsPicture, let layer {
            let mask = layer.mask as? CAShapeLayer ?? CAShapeLayer()
            let path = CGMutablePath()
            path.addRoundedRect(in: mediaFrame, cornerWidth: radius, cornerHeight: radius)
            path.addRect(CGRect(x: 0, y: 0, width: bounds.width, height: mediaFrame.minY))
            mask.frame = bounds
            mask.path = path
            layer.mask = mask
        } else {
            layer?.mask = nil
        }
        CATransaction.commit()
        // A held call's caption under the avatar names the person: a pill at the tile's corner would float alone below it
        // (N28L-16).
        pill.isHidden = !(showsPill || compactIdentity) || pillWords.stringValue.isEmpty || heldCaptionHeight > 0
        let height = compactIdentity ? CallVisualMetrics.compactIdentityHeight : CallWindowMetrics.pillHeight
        let inset = compactIdentity ? 0 : CallWindowMetrics.pillInset
        let padding = compactIdentity ? 0 : CallVisualMetrics.namePillPadding
        let glyphWidth = muted ? CallVisualMetrics.muteGlyph + CallVisualMetrics.muteGlyphGap : 0
        let wordsWidth = min(ceil(pillWords.fittingSize.width), max(0, bounds.width - 2 * inset - 2 * padding - glyphWidth))
        let pillWidth = 2 * padding + glyphWidth + wordsWidth
        let pillLeading = compactIdentity ? (bounds.midX - pillWidth / 2).rounded() : inset
        pill.frame = CGRect(x: pillLeading, y: inset, width: pillWidth, height: height)
        pill.layer?.cornerRadius = height / 2
        pillGlyph.frame = CGRect(x: padding, y: 0, width: CallVisualMetrics.muteGlyph, height: height)
        let wordsHeight = ceil(pillWords.fittingSize.height)
        pillWords.frame = CGRect(x: padding + glyphWidth, y: ((height - wordsHeight) / 2).rounded(), width: wordsWidth, height: wordsHeight)
        invitedDim.frame = mediaFrame
        let badgeSize = badge.fittingSize
        badge.frame = CGRect(x: 0, y: mediaFrame.height - badgeSize.height, width: badgeSize.width, height: badgeSize.height)
    }

    /// Resolves the colours in the new appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    /// The tile's, the pill's and the badge's colours.
    private func paint() {
        let roles = colours(effectiveAppearance)
        layer?.backgroundColor = compactIdentity ? nil : roles.tile.cgColor
        pill.layer?.backgroundColor = compactIdentity ? nil : roles.pill.cgColor
        invitedDim.layer?.backgroundColor = roles.dim.cgColor
        pillWords.textColor = roles.text
        pillGlyph.contentTintColor = roles.text
    }
}

/// The resolved participant-tile roles in the current appearance.
package struct CallParticipantColours {
    /// The participant tile's backing.
    let tile: NSColor
    /// The name capsule.
    let pill: NSColor
    /// The veil shown while the peer is being invited.
    let dim: NSColor
    /// Name and microphone glyph ink.
    let text: NSColor
    /// The invited badge.
    let badge: NSColor
    /// The paper plane on the invited badge.
    let badgeInk: NSColor

    /// Supplies the current semantic colours.
    package init(tile: NSColor, pill: NSColor, dim: NSColor, text: NSColor, badge: NSColor, badgeInk: NSColor) {
        self.tile = tile
        self.pill = pill
        self.dim = dim
        self.text = text
        self.badge = badge
        self.badgeInk = badgeInk
    }
}
