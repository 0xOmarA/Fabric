import AppKit
import FabricComponents
import FabricCore
import Testing

/// The profile card fits the visible details and actions in every native appearance.
@MainActor
struct ProfilePopoverGalleryTests {
    /// The portrait and button row hold their measured geometry when either optional detail or Message is absent.
    @Test(arguments: ComponentGalleryAppearance.allCases, [0, 1, 2])
    func profileCardFitsOnlyAvailableContent(appearance: ComponentGalleryAppearance, detailCount: Int) throws {
        // Arrange
        let photo = PersonPictureView(size: .avatar(ProfilePopoverMetrics.photoSide))
        photo.show(.generated(try UserId("@mara:example.org")))
        let name = NSTextField(labelWithString: "Mara")
        let user = NSTextField(labelWithString: "@mara:example.org")
        let status = NSTextField(labelWithString: "Away for lunch")
        let time = NSTextField(labelWithString: "4:25 PM local time")
        let colours = DetailsGalleryPictures.palette(appearance)
        for label in [name, user, status, time] { label.textColor = colours.ink }
        let message = DetailsGalleryPictures.button("Message", ink: colours.ink)
        let profile = DetailsGalleryPictures.button("View Profile", ink: colours.ink)
        let details: [ProfilePopover.Detail] = [
            .init(label: status, glyph: NSTextField(labelWithString: "💬"), fitGlyph: true),
            .init(label: time, glyph: DetailsGlyphs.decorativeView(DetailsGlyphs.clock(side: ProfilePopoverMetrics.glyphSide))),
        ]
        let card = ProfilePopover(
            portrait: photo, name: name, user: user, details: Array(details.prefix(detailCount)),
            actions: detailCount == 0 ? [profile] : [message, profile])

        // Act
        let size = CGSize(width: 340, height: card.height)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            card.frame.size = size
            card.layoutPopover(background: colours.card, divider: colours.rule)
            return card
        })

        try DetailsGalleryPictures.write(bitmap, named: "profile-popover-\(detailCount)", appearance: appearance)

        // Assert
        #expect(bitmap.pixelsWide == 680)
        #expect(photo.frame == CGRect(x: 16, y: 16, width: 72, height: 72))
        #expect(name.frame.minX == 100 && user.frame.minX == 100)
        #expect(user.frame.minY - name.frame.maxY == 2)
        #expect(profile.frame.size == CGSize(width: detailCount == 0 ? 304 : 148, height: 28))
        #expect(profile.frame.maxX == 322)
        #expect(size.height - profile.frame.maxY >= 16 && size.height - profile.frame.maxY < 17)
        let expectedHeights: [CGFloat] = [169, 204, 230]
        #expect(expectedHeights.dropFirst(detailCount).first == size.height)
        if detailCount == 2 {
            #expect(time.frame.minY - status.frame.minY == 26)
        }
    }
}
