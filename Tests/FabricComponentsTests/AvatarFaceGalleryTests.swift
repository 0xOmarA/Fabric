import AppKit
import FabricComponents
import FabricCore
import Testing

/// Checks the corner marks, compact count and both overlapping portrait arrangements.
@MainActor
struct AvatarFaceGalleryTests {
    /// All of the portrait arrangements keep their measurements and preserve the underlying artwork.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func portraitsAndGroupsKeepTheirArtworkAndSpacing(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let user = try UserId("@portrait:example.org")
        let other = try UserId("@other:example.org")
        let plain = Self.avatar(side: 36, user: user)
        let online = Self.avatar(side: 36, user: user)
        let away = Self.avatar(side: 36, user: other)
        let badged = Self.avatar(side: 36, user: other)
        let unknown = Self.avatar(side: 36)
        let first = Self.avatar(side: 24, user: user)
        let second = Self.avatar(side: 24, user: other)
        let faces = (0..<4).map { Self.avatar(side: 20, user: $0.isMultiple(of: 2) ? user : other) }
        let count = Self.countTile(3)
        let many = Self.countTile(12)
        let artwork = try #require(online.picture.artworkIdentity)
        let inset = CGPoint(x: 3.6, y: 3.6)
        let ink = NSColor.systemGreen
        let badge = PersonPictureState.generated(user).menuImage(size: .avatar(14.4))
        let surface = MessageGalleryPictures.panel(CGRect(x: 0, y: 0, width: 248, height: 118))

        // Act
        online.showMark(.presence(ink: ink, ring: false, inset: inset))
        away.showMark(.presence(ink: ink, ring: true, inset: inset))
        badged.showMark(.badge(badge))
        let stack = PortraitPileView(first: first, second: second, side: 36, cutOut: 2)
        let pile = PortraitPileView(faces: faces, side: 20, cutOutWidth: { _ in 1.5 })
        for (index, avatar) in [plain, online, away, badged, unknown].enumerated() {
            avatar.frame.origin = CGPoint(x: 16 + CGFloat(index) * 44, y: 68)
            surface.addSubview(avatar)
        }
        stack.frame.origin = CGPoint(x: 16, y: 14)
        pile.frame.origin = CGPoint(x: 76, y: 22)
        count.frame.origin = CGPoint(x: 150, y: 22)
        many.frame.origin = CGPoint(x: 184, y: 22)
        for group in [stack, pile, count, many] as [NSView] {
            surface.addSubview(group)
        }
        let bitmap = try #require(ComponentGallery.bitmap(size: surface.frame.size, appearance: appearance) { _ in surface })
        try MessageGalleryPictures.save(bitmap, as: "avatar-marks-and-groups-\(appearance)")

        // Assert
        #expect(online.picture.artworkIdentity === artwork)
        #expect(plain.cutOut == nil)
        #expect(online.presenceColour != nil && away.presenceColour != nil)
        let frame = try #require(online.frameForPresence(inset: inset))
        #expect(abs(frame.midX - 32.4) < 0.001 && abs(frame.midY - 3.6) < 0.001)
        #expect(online.cutOut?.contains(CGPoint(x: frame.midX, y: frame.midY)) == true)
        #expect(badged.cutOut != nil && badged.presenceColour == nil)
        #expect(first.frame.origin == CGPoint(x: 0, y: 12) && first.layer?.mask != nil)
        #expect(second.frame.origin == CGPoint(x: 12, y: 0) && second.layer?.mask == nil)
        #expect(pile.frame.width == 50 && pile.subviews.count == 3)
        #expect(faces.first?.layer?.mask == nil && faces.dropFirst().first?.layer?.mask != nil)
        #expect(count.label.stringValue == "3" && many.label.stringValue == "9+")
    }

    /// A known person or a neutral picture with the established 20–36 point corner geometry.
    private static func avatar(side: CGFloat, user: UserId? = nil) -> AvatarFace {
        let face = AvatarFace(side: side, metrics: AvatarFace.Metrics(
            presenceDiameter: side > 24 ? 12 : 8, ringWidth: side > 24 ? 2 : 1.5, badgeSide: max(10, side * 0.4), cutOut: side > 24 ? 2 : 1.5))
        face.applyAppearance(unknownFill: .quaternaryLabelColor, mark: .none)
        if let user {
            face.picture.show(.generated(user))
        }
        return face
    }

    /// A compact tile on the gallery's sidebar-like surface.
    private static func countTile(_ count: Int) -> AvatarCountTile {
        AvatarCountTile(count: count, side: 20, font: .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)) { _ in
            AvatarCountTile.Palette(fill: .controlBackgroundColor, edge: .separatorColor, ink: .labelColor)
        }
    }
}
