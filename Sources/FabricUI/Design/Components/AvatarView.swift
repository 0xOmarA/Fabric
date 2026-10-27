package import AppKit
package import Foundation

/// The sizes an avatar may take (DESIGN.md C1), named by their diameter in points.
nonisolated package enum AvatarSize: Int, CaseIterable, Sendable {
    /// 16 pt.
    case size16 = 16
    /// 20 pt.
    case size20 = 20
    /// 22 pt.
    case size22 = 22
    /// 28 pt (transcript).
    case size28 = 28
    /// 32 pt (compact rows).
    case size32 = 32
    /// 40 pt (rows, the title chip).
    case size40 = 40
    /// 50 pt (the details composite).
    case size50 = 50
    /// 60 pt (the details avatar).
    case size60 = 60
    /// 64 pt (the room intro).
    case size64 = 64
    /// 70 pt (the member grid).
    case size70 = 70
    /// 72 pt (pinned tiles).
    case size72 = 72

    /// The diameter in points.
    package var diameter: CGFloat {
        CGFloat(rawValue)
    }
}

/// What an avatar shows: a decoded image, or the monogram that stands in while there is none (never an empty circle).
nonisolated package enum AvatarFace: Sendable {
    /// The image, centre-cropped to the circle.
    case image(CGImage)
    /// A monogram.
    case monogram(MonogramContent, MonogramSubject)
}

/// The small circle at an avatar's bottom trailing edge (a room's space, a server notice's seal, an account).
nonisolated package enum AvatarBadge: Sendable {
    /// No badge.
    case none
    /// A face in the badge circle.
    case face(AvatarFace)
    /// A symbol in the badge circle (`checkmark.seal.fill` of a server notice).
    case symbol(SymbolRole)
}

/// Whether an avatar casts the pinned tile's soft shadow.
nonisolated package enum AvatarShadow: Sendable, Hashable {
    /// No shadow (every avatar but a pinned one).
    case none
    /// Black 30 percent, blur 8, y offset 3 [M 09].
    case pinned
}

/// A single avatar (DESIGN.md C1): a layer-backed circle (`cornerRadius = diameter / 2`, `masksToBounds`) with an image
/// layer, or a monogram while there is no image; an optional badge on a 2 pt ring of the background; the pinned tile's
/// shadow. Decorative for accessibility unless it is a button.
///
/// ```swift
/// let avatar = AvatarView(size: .size40)
/// avatar.show(.monogram(.initials("AC"), .person))
/// ```
package final class AvatarView: NSView {
    /// The avatar's size.
    package let size: AvatarSize
    /// The circle holding the face.
    private let circle = CALayer()
    /// The badge's ring and face.
    private let badgeLayer = CALayer()
    /// What the avatar shows.
    package private(set) var face: AvatarFace = .monogram(.person, .person)
    /// The badge.
    package private(set) var badge: AvatarBadge = .none
    /// The shadow.
    package var pinnedShadow: AvatarShadow = .none {
        didSet { applyShadow() }
    }
    /// The colour of the badge's ring: the background the avatar sits on.
    package var ringColour: NSColor = FabricColor.color(.transcriptBackground) {
        didSet { needsDisplay = true; updateFace() }
    }

    /// An avatar of `size`.
    package init(size: AvatarSize) {
        self.size = size
        super.init(frame: CGRect(x: 0, y: 0, width: size.diameter, height: size.diameter))
        wantsLayer = true
        layer?.masksToBounds = false
        circle.frame = bounds
        circle.cornerRadius = size.diameter / 2
        circle.masksToBounds = true
        circle.contentsGravity = .resizeAspectFill
        layer?.addSublayer(circle)
        layer?.addSublayer(badgeLayer)
        setAccessibilityElement(false)
        updateFace()
    }

    /// Avatars are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The avatar's natural size.
    override package var intrinsicContentSize: NSSize {
        NSSize(width: size.diameter, height: size.diameter)
    }

    /// Shows `face`.
    package func show(_ face: AvatarFace) {
        self.face = face
        updateFace()
    }

    /// Shows `badge` (only single avatars take one: on a composite it reads as a third person).
    package func show(_ badge: AvatarBadge) {
        self.badge = badge
        updateFace()
    }

    /// Redraws in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateFace()
    }

    /// The badge's diameter: 40 percent of the avatar, at least 12.
    package var badgeDiameter: CGFloat {
        FabricMetric.avatarBadgeDiameter(avatar: size.diameter)
    }

    /// The badge's frame in the view: at the bottom trailing edge, its ring included.
    package var badgeFrame: CGRect {
        let diameter = badgeDiameter
        let ring = FabricMetric[.avatarBadgeRing]
        let trailing = userInterfaceLayoutDirection == .rightToLeft ? 0 : size.diameter - diameter
        return CGRect(x: trailing, y: 0, width: diameter, height: diameter).insetBy(dx: -ring, dy: -ring)
    }

    /// Redraws the face and the badge. Layer contents are `NSImage`s with drawing handlers, so Core Animation draws
    /// them at the layer's own scale.
    private func updateFace() {
        let appearance = DesignAppearance(effectiveAppearance)
        circle.contents = Self.image(of: face, diameter: size.diameter, appearance: appearance)
        switch badge {
        case .none:
            badgeLayer.isHidden = true
        case .face(let badgeFace):
            badgeLayer.isHidden = false
            badgeLayer.contents = badgeImage(content: Self.image(of: badgeFace, diameter: badgeDiameter, appearance: appearance))
        case .symbol(let role):
            badgeLayer.isHidden = false
            badgeLayer.contents = badgeImage(content: symbolImage(role, appearance: appearance))
        }
        badgeLayer.frame = badgeFrame
    }

    /// The badge drawn on its ring.
    private func badgeImage(content: NSImage) -> NSImage {
        let frame = badgeFrame
        let ring = FabricMetric[.avatarBadgeRing]
        return NSImage(size: frame.size, flipped: false) { [ringColour] rect in
            ringColour.setFill()
            NSBezierPath(ovalIn: rect).fill()
            let inner = rect.insetBy(dx: ring, dy: ring)
            NSBezierPath(ovalIn: inner).addClip()
            content.draw(in: inner)
            return true
        }
    }

    /// A symbol on the badge's grey disc.
    private func symbolImage(_ role: SymbolRole, appearance: DesignAppearance) -> NSImage {
        let diameter = badgeDiameter
        return NSImage(size: CGSize(width: diameter, height: diameter), flipped: false) { rect in
            FabricColor.resolved(.monogramBottom, in: appearance).color.setFill()
            NSBezierPath(ovalIn: rect).fill()
            if let symbol = FabricSymbol.image(role, pointSize: diameter * 0.6, weight: .semibold) {
                let size = symbol.size
                symbol.draw(in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
            }
            return true
        }
    }

    /// Applies the pinned shadow or none, as the view's `NSShadow` (DESIGN.md C1). AppKit owns the shadow properties of
    /// a layer-backed view's layer and sets them from `shadow` whenever it updates the layer, so a shadow written to the
    /// layer directly can be reset to none (the light renders drew none, W14.1's probe of 2026-10-23).
    private func applyShadow() {
        switch pinnedShadow {
        case .none:
            shadow = nil
        case .pinned:
            let pinned = NSShadow()
            pinned.shadowColor = NSColor(white: 0, alpha: Self.pinnedShadowAlpha)
            pinned.shadowBlurRadius = Self.pinnedShadowBlur
            pinned.shadowOffset = CGSize(width: 0, height: -Self.pinnedShadowOffset)
            shadow = pinned
        }
    }

    /// The pinned shadow's opacity.
    package static let pinnedShadowAlpha: CGFloat = 0.3
    /// The pinned shadow's blur.
    package static let pinnedShadowBlur: CGFloat = 8
    /// The pinned shadow's downward offset.
    package static let pinnedShadowOffset: CGFloat = 3

    /// A face as an image of `diameter` points.
    package static func image(of face: AvatarFace, diameter: CGFloat, appearance: DesignAppearance) -> NSImage {
        switch face {
        case .image(let image):
            return NSImage(cgImage: image, size: CGSize(width: diameter, height: diameter))
        case .monogram(let content, let subject):
            return MonogramRenderer.image(content, subject: subject, diameter: diameter, appearance: appearance)
        }
    }
}

/// Where a composite's backing disc shows (DESIGN.md 2.6 `compositeBacking`).
nonisolated package enum CompositeBacking: Sendable, Hashable, CaseIterable {
    /// No disc: rows and unselected pins.
    case none
    /// A faint disc: behind the title chip's and the details header's composites.
    case faint
    /// A darkened disc: behind a selected pin's composite.
    case selectedPin

    /// The disc's colour role, if any.
    package var role: ColourRole? {
        switch self {
        case .none: nil
        case .faint: .compositeBackingFaint
        case .selectedPin: .compositeBackingSelected
        }
    }
}

/// A group's composite avatar (DESIGN.md C1): a large member circle at the top leading corner (55 percent of the
/// diameter) and a smaller one overlapping at the bottom trailing corner (33 percent), each with a 1.5 pt ring of the
/// background; exactly two circles, never a third and never a badge. With one other member it is that member's avatar
/// alone.
///
/// ```swift
/// let composite = CompositeAvatarView(diameter: 40, backing: .none)
/// composite.show(members: [aliceFace, bobFace])
/// ```
package final class CompositeAvatarView: NSView {
    /// The composite's diameter.
    package let diameter: CGFloat
    /// The backing disc.
    package var backing: CompositeBacking {
        didSet { needsDisplay = true }
    }
    /// The members shown, at most two.
    package private(set) var members: [AvatarFace] = []
    /// The colour of the rings: the background the composite sits on.
    package var ringColour: NSColor = FabricColor.color(.transcriptBackground) {
        didSet { needsDisplay = true }
    }

    /// The large circle's share of the diameter.
    package static let largeShare: CGFloat = 0.55
    /// The small circle's share of the diameter.
    package static let smallShare: CGFloat = 0.33
    /// The ring around each member circle.
    package static let ringWidth: CGFloat = 1.5
    /// How far the large circle's centre sits from the top and leading edges, as a share of the diameter: inset from
    /// the disc's edge, so both members sit inside a backing disc [M 50b].
    package static let largeCentreShare: CGFloat = 0.38

    /// A composite of `diameter` points.
    package init(diameter: CGFloat, backing: CompositeBacking) {
        self.diameter = diameter
        self.backing = backing
        super.init(frame: CGRect(x: 0, y: 0, width: diameter, height: diameter))
        setAccessibilityElement(false)
    }

    /// Composites are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows the first two of `members`; one member shows alone, filling the circle.
    package func show(members: [AvatarFace]) {
        self.members = Array(members.prefix(2))
        needsDisplay = true
    }

    /// The frames of the member circles, large first, in view coordinates (not flipped). The large circle's centre is
    /// `largeCentreShare` of the diameter in from the top leading corner; the small one sits down the diagonal toward
    /// the bottom trailing corner with the circles touching, so its ring overlaps the large circle by the ring's width
    /// [M 50b]. Both stay inside the disc, whatever the diameter.
    package var memberFrames: [CGRect] {
        switch members.count {
        case 0: return []
        case 1: return [bounds]
        default:
            let largeRadius = diameter * Self.largeShare / 2
            let smallRadius = diameter * Self.smallShare / 2
            let largeInset = diameter * Self.largeCentreShare
            let smallInset = largeInset + (largeRadius + smallRadius) / CGFloat(2).squareRoot()
            let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
            let largeCentre = CGPoint(x: rightToLeft ? bounds.maxX - largeInset : bounds.minX + largeInset, y: bounds.maxY - largeInset)
            let smallCentre = CGPoint(x: rightToLeft ? bounds.maxX - smallInset : bounds.minX + smallInset, y: bounds.maxY - smallInset)
            return [Self.circle(centre: largeCentre, radius: largeRadius), Self.circle(centre: smallCentre, radius: smallRadius)]
        }
    }

    /// The square holding a circle of `radius` around `centre`.
    private static func circle(centre: CGPoint, radius: CGFloat) -> CGRect {
        CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius)
    }

    /// Draws the backing disc and the members.
    override package func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        let appearance = DesignAppearance(effectiveAppearance)
        let disc = members.count > 1 ? backing.role.map { FabricColor.resolved($0, in: appearance).color } : nil
        if let disc {
            disc.setFill()
            NSBezierPath(ovalIn: bounds).fill()
        }
        for (frame, face) in zip(memberFrames, members) {
            if members.count > 1 {
                // The ring is the background the composite sits on, seen through the disc where one shows [M 50b].
                let ring = NSBezierPath(ovalIn: frame.insetBy(dx: -Self.ringWidth, dy: -Self.ringWidth))
                ringColour.setFill()
                ring.fill()
                if let disc {
                    disc.setFill()
                    ring.fill()
                }
            }
            context.saveGState()
            context.addEllipse(in: frame)
            context.clip()
            AvatarView.image(of: face, diameter: frame.width, appearance: appearance).draw(in: frame)
            context.restoreGState()
        }
    }
}

/// Which members a group's composite shows (DESIGN.md C1): the two most recent speakers other than the user, then the
/// first joined members, never the user.
nonisolated package enum CompositeMembers {
    /// Up to two members, in the order the composite draws them (large first).
    package static func pick<Member: Hashable>(recentSpeakers: [Member], joinedMembers: [Member], ownUser: Member) -> [Member] {
        var picked: [Member] = []
        for member in recentSpeakers + joinedMembers where member != ownUser && !picked.contains(member) {
            picked.append(member)
            if picked.count == 2 {
                break
            }
        }
        return picked
    }
}
