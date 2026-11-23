public import AppKit

/// A rounded picture with a presence indicator or a badge cut out of its trailing corner (C28 and C29).
open class AvatarFace: NSView {
    /// The measurements for the two kinds of corner mark at this portrait size.
    package struct Metrics {
        /// The presence diameter, when this size has room for a dot.
        let presenceDiameter: CGFloat?
        /// The width of the away ring.
        let ringWidth: CGFloat
        /// The badge's side.
        let badgeSide: CGFloat
        /// The gap around either overlaid mark.
        let cutOut: CGFloat

        /// Accepts the measurements for the current size from the avatar tokens.
        package init(presenceDiameter: CGFloat?, ringWidth: CGFloat, badgeSide: CGFloat, cutOut: CGFloat) {
            self.presenceDiameter = presenceDiameter
            self.ringWidth = ringWidth
            self.badgeSide = badgeSide
            self.cutOut = cutOut
        }
    }

    /// The resolved mark to place on the current picture.
    package enum Mark {
        /// The whole picture shows.
        case none
        /// A filled dot or an away ring at the specified inset.
        case presence(ink: NSColor, ring: Bool, inset: CGPoint)
        /// The prepared seal or the overlapping picture.
        case badge(Any?)
    }

    /// The picture's side in points.
    package let side: CGFloat
    /// The view that binds the picture and draws it at its measured size.
    package let picture: PersonPictureView
    /// The mark measurements for this avatar.
    private let metrics: Metrics
    /// The layer for a presence dot or ring.
    private let presence = CAShapeLayer()
    /// The layer for the seal or overlapping picture.
    private let badge = CALayer()
    /// The mark currently presented by these layers.
    private var visibleMark: Mark = .none
    /// How far a corner badge hangs past each edge.
    private static let badgeOverhang: CGFloat = 2

    /// Starts with an unknown portrait and hidden marks.
    package init(side: CGFloat, metrics: Metrics) {
        self.side = side
        self.metrics = metrics
        picture = PersonPictureView(size: .avatar(side))
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        wantsLayer = true
        layer?.masksToBounds = false
        picture.frame = bounds
        addSubview(picture)
        presence.isHidden = true
        presence.zPosition = 1
        layer?.addSublayer(presence)
        badge.isHidden = true
        badge.zPosition = 1
        badge.cornerCurve = .continuous
        badge.masksToBounds = true
        badge.contentsGravity = .resizeAspectFill
        layer?.addSublayer(badge)
        setAccessibilityElement(false)
    }

    /// Avatars are built in code.
    public required init?(coder: NSCoder) { nil }

    /// The slot size stays fixed when the image or its mark changes.
    override public var intrinsicContentSize: NSSize {
        NSSize(width: side, height: side)
    }

    /// The radius from C28's picture table.
    package var cornerRadius: CGFloat {
        PersonPictureTokens.radius(side: side)
    }

    /// The presence diameter at this size, if the avatar carries a mark.
    package var presenceDiameter: CGFloat? {
        metrics.presenceDiameter
    }

    /// Places a dot using distances from the trailing edge and from the bottom.
    package func frameForPresence(inset: CGPoint) -> CGRect? {
        guard let diameter = metrics.presenceDiameter else { return nil }
        let centreX = userInterfaceLayoutDirection == .rightToLeft ? inset.x : side - inset.x
        return CGRect(x: centreX - diameter / 2, y: inset.y - diameter / 2, width: diameter, height: diameter)
    }

    /// The visible presence colour, independent of the picture's fill.
    package var presenceColour: CGColor? {
        presence.isHidden ? nil : (presence.fillColor ?? presence.strokeColor)
    }

    /// Places the badge at the bottom trailing corner.
    package var badgeFrame: CGRect {
        let overhang = Self.badgeOverhang
        let x = userInterfaceLayoutDirection == .rightToLeft ? -overhang : side - metrics.badgeSide + overhang
        return CGRect(x: x, y: -overhang, width: metrics.badgeSide, height: metrics.badgeSide)
    }

    /// The current notch in the picture, including the gap around the mark.
    package var cutOut: CGPath? {
        let cut = metrics.cutOut
        switch visibleMark {
        case .none:
            return nil
        case .presence(_, _, let inset):
            return frameForPresence(inset: inset).map { ComponentShapes.ellipse($0.insetBy(dx: -cut, dy: -cut)) }
        case .badge:
            let frame = badgeFrame.insetBy(dx: -cut, dy: -cut)
            let radius = PersonPictureTokens.radius(side: badgeFrame.width) + cut
            return ComponentShapes.roundedRect(frame, radius: radius)
        }
    }

    /// Restyles the unknown picture and its overlapping mark together.
    package func applyAppearance(unknownFill: NSColor, mark: Mark) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = bounds
        picture.unknownFill = unknownFill
        showMark(mark)
        CATransaction.commit()
    }

    /// Replaces the mark and its mask in place, with no layout or picture request.
    package func showMark(_ mark: Mark) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        visibleMark = mark
        if let hole = cutOut {
            let mask = CAShapeLayer()
            let path = CGMutablePath()
            path.addRect(bounds.insetBy(dx: -side, dy: -side))
            path.addPath(hole)
            mask.path = path
            mask.fillRule = .evenOdd
            picture.applyPictureMask(mask)
        } else {
            picture.applyPictureMask(nil)
        }

        presence.isHidden = true
        badge.isHidden = true
        switch mark {
        case .none:
            break
        case .presence(let ink, let ring, let inset):
            guard let frame = frameForPresence(inset: inset) else { return }
            presence.isHidden = false
            let width = ring ? metrics.ringWidth : 0
            presence.path = ComponentShapes.ellipse(frame.insetBy(dx: width / 2, dy: width / 2))
            presence.fillColor = ring ? nil : ink.cgColor
            presence.strokeColor = ring ? ink.cgColor : nil
            presence.lineWidth = width
        case .badge(let artwork):
            badge.isHidden = false
            badge.frame = badgeFrame
            badge.cornerRadius = PersonPictureTokens.radius(side: badgeFrame.width)
            badge.contents = artwork
        }
    }
}
