public import AppKit

/// The native picture, placeholder and video treatments inside a measured transcript tile (DESIGN C42).
@MainActor
package enum MessageMediaTile {
    /// The outer picture and tile radius.
    private static let cornerRadius: CGFloat = 8
    /// The edge around the tile or the delivered picture.
    private static let edge: CGFloat = 1
    /// The inset around the placeholder's contents.
    private static let placeholderInset: CGFloat = 8
    /// The minimum tile size that can show all its words.
    private static let wordsSize = CGSize(width: 120, height: 80)
    /// The vertical space allotted to a glyph or action.
    private static let glyphRow: CGFloat = 22
    /// The two-line title's visible height.
    private static let titleHeight: CGFloat = 34
    /// The two-line title's native measurement proposal.
    private static let titleProposal: CGFloat = 40
    /// The detail's native measurement proposal.
    private static let detailProposal: CGFloat = 20
    /// The gap between successive tile parts.
    private static let rowGap: CGFloat = 6
    /// The video badge margin.
    private static let videoInset: CGFloat = 6
    /// The video badge height.
    private static let videoBadgeHeight: CGFloat = 18
    /// The horizontal padding in a video badge.
    private static let videoBadgePadding: CGFloat = 12
    /// The inset of the animated-picture control from the lower corner.
    private static let animationInset: CGFloat = 6
    /// The photo placeholder glyph.
    package static let photoGlyph: CGFloat = 20
    /// The failure glyph.
    package static let failureGlyph: CGFloat = 18
    /// The glyph inside Load or Try Again.
    package static let actionGlyph: CGFloat = 11

    /// The tile's backing and ink in the current appearance.
    package struct Palette {
        /// The empty or blurred preview's plate.
        let fill: NSColor
        /// The outline around the plate or delivered picture.
        let border: NSColor
        /// The title, detail and placeholder glyph.
        let metadata: NSColor
        /// The video badges' backdrop.
        let badge: NSColor

        /// Takes semantic colours resolved by the transcript.
        package init(fill: NSColor, border: NSColor, metadata: NSColor, badge: NSColor) {
            self.fill = fill
            self.border = border
            self.metadata = metadata
            self.badge = badge
        }
    }

    /// Installs the aspect-fit preview and the smaller independently framed picture.
    package static func install(on layer: CALayer?, picture: CALayer) {
        layer?.cornerRadius = cornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = edge
        layer?.contentsGravity = .resizeAspect
        picture.contentsGravity = .resize
        // The picture appears, moves and changes at once: Core Animation's default actions would fade it in from blank
        // on every show, a visible flicker when a conversation is shown again.
        picture.actions = ["hidden": NSNull(), "contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "cornerRadius": NSNull(),
                           "borderColor": NSNull(), "opacity": NSNull()]
        picture.cornerCurve = .continuous
        picture.masksToBounds = true
        picture.borderWidth = edge
        picture.isHidden = true
        layer?.insertSublayer(picture, at: 0)
    }

    /// The tile's native glyph fits its slot without stretching.
    package static func glyph() -> NSImageView {
        let glyph = NSImageView()
        glyph.imageScaling = .scaleProportionallyDown
        return glyph
    }

    /// Gives the title and detail the same native truncation and alignment.
    package static func label(font: NSFont) -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.font = font
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 2
        return label
    }

    /// Gives duration and size a measured single-line badge.
    package static func badge(font: NSFont, ink: NSColor) -> NSTextField {
        let badge = NSTextField(labelWithString: "")
        badge.font = font
        badge.textColor = ink
        badge.alignment = .center
        badge.lineBreakMode = .byTruncatingTail
        badge.wantsLayer = true
        badge.layer?.cornerRadius = videoBadgeHeight / 2
        badge.isHidden = true
        return badge
    }

    /// Keeps the delivered picture's edge on its own layer and the backing clear around it.
    package static func apply(
        to layer: CALayer?, picture: CALayer, glyph: NSImageView, labels: [NSTextField], badges: [NSTextField],
        showsPicture: Bool, appearance: NSAppearance, resolve: () -> Palette
    ) {
        appearance.performAsCurrentDrawingAppearance {
            let palette = resolve()
            layer?.backgroundColor = showsPicture ? nil : palette.fill.cgColor
            layer?.borderColor = showsPicture ? nil : palette.border.cgColor
            layer?.borderWidth = showsPicture ? 0 : edge
            picture.borderColor = palette.border.cgColor
            glyph.contentTintColor = palette.metadata
            for label in labels { label.textColor = palette.metadata }
            let dim = palette.badge.cgColor
            for badge in badges { badge.layer?.backgroundColor = dim }
        }
    }

    /// Fits the picture at the leading top of its reserved box and keeps its aspect.
    package static func pictureFrame(imageSize: CGSize, available: CGSize, in bounds: CGRect, rightToLeft: Bool) -> NSRect {
        let fit = min(available.width / imageSize.width, available.height / imageSize.height)
        let size = CGSize(width: min((imageSize.width * fit).rounded(), bounds.width), height: min((imageSize.height * fit).rounded(), bounds.height))
        let x = rightToLeft ? bounds.maxX - size.width : bounds.minX
        return NSRect(x: x, y: bounds.maxY - size.height, width: size.width, height: size.height)
    }

    /// Moves the picture and its radius without an animation during row measurement.
    package static func place(picture: CALayer, in frame: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = frame
        picture.cornerRadius = min(cornerRadius, (min(frame.width, frame.height) / 2).rounded(.down))
        CATransaction.commit()
    }

    /// Places the animated-picture control at the lower corner of an unflipped tile.
    package static func placeAnimationControl(_ control: NSButton, in bounds: CGRect, picture: CGRect? = nil, rightToLeft: Bool = false) {
        let side = MessagePicturePlayButton.side
        let needed = side + 2 * animationInset
        let edge = picture.flatMap { $0.width >= needed && $0.height >= needed ? $0 : nil } ?? bounds
        let x = rightToLeft ? edge.minX + animationInset : edge.maxX - animationInset - side
        control.frame = CGRect(x: min(max(bounds.minX, x), max(bounds.maxX - side, bounds.minX)),
                               y: edge.minY + animationInset, width: side, height: side)
    }

    /// Centres the readable placeholder parts and keeps a compact action within narrow tiles.
    package static func placePlaceholder(in bounds: CGRect, glyph: NSImageView, title: NSTextField, detail: NSTextField, action: NSButton) {
        let width = max(bounds.width - 2 * placeholderInset, 0)
        let roomy = bounds.width >= wordsSize.width && bounds.height >= wordsSize.height
        let showsButton = !action.isHidden
        title.isHidden = !roomy || title.stringValue.isEmpty
        detail.isHidden = !roomy || detail.stringValue.isEmpty
        glyph.isHidden = !roomy && showsButton
        action.imagePosition = roomy ? .imageLeading : .imageOnly
        var parts: [(NSView, CGFloat)] = []
        if !glyph.isHidden { parts.append((glyph, glyphRow)) }
        if !title.isHidden {
            parts.append((title, min(ceil(title.sizeThatFits(NSSize(width: width, height: titleProposal)).height), titleHeight)))
        }
        if !detail.isHidden {
            parts.append((detail, ceil(detail.sizeThatFits(NSSize(width: width, height: detailProposal)).height)))
        }
        if showsButton { parts.append((action, glyphRow)) }
        let total = parts.map(\.1).reduce(0, +) + rowGap * CGFloat(max(parts.count - 1, 0))
        var top = bounds.height - max((bounds.height - total) / 2, 0)
        for (view, height) in parts {
            let viewWidth = view === action ? min(ceil(action.fittingSize.width), width) : width
            view.frame = NSRect(x: ((bounds.width - viewWidth) / 2).rounded(), y: (top - height).rounded(), width: viewWidth, height: height)
            top -= height + rowGap
        }
    }

    /// Gives the video play mark and its duration and size separate room inside the tile.
    package static func placeVideo(in bounds: CGRect, play: VideoPlayMarkView, duration: NSTextField, size: NSTextField, rightToLeft: Bool) {
        let margin = videoInset
        let height = videoBadgeHeight
        let badgeSpace = duration.isHidden && size.isHidden ? 0 : height + margin
        play.placePlayCircle(in: NSRect(x: 0, y: badgeSpace, width: bounds.width, height: max(bounds.height - badgeSpace, 0)))
        let both = !duration.isHidden && !size.isHidden
        let available = max(both ? (bounds.width - 3 * margin) / 2 : bounds.width - 2 * margin, 0)
        for badge in [duration, size] where !badge.isHidden {
            let width = min(ceil(badge.intrinsicContentSize.width) + videoBadgePadding, available)
            let atRight = (badge === duration) != rightToLeft
            badge.frame = NSRect(x: atRight ? bounds.width - margin - width : margin, y: margin, width: width, height: height)
        }
    }
}

/// The native action that plays a still animated picture once, separate from the video tile's passive mark: the viewer's
/// Play circle, so it shows the pointer resting on it and a press as the viewer's does (B-94: the transcript's circle had
/// no hover face of its own).
open class MessagePicturePlayButton: MediaViewerPlayButton {
    /// The C42 circle's side.
    package static let side = MediaViewerMetrics.playSide
    /// Its play symbol's size.
    package static let glyph: CGFloat = 11

    /// Installs the visual action with the host's native image, colour roles and tooltip; `fill` is the circle's rest
    /// colour, made denser on hover and press by the viewer's steps.
    package init(image: NSImage?, ink: NSColor, tooltip: String, fill: @escaping () -> NSColor) {
        super.init()
        self.image = image
        contentTintColor = ink
        toolTip = tooltip
        plateColour = { plate in
            let rest = fill()
            return MediaViewerPlayButton.fill(rest.usingColorSpace(.sRGB) ?? rest, for: plate)
        }
    }

    /// Picture actions are created with their name and asset in code.
    public required init?(coder: NSCoder) { nil }
}
