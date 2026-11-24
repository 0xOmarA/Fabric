import AppKit
import FabricComponents
import Testing

/// The native glass heading on the profile and the pages it pushes.
@MainActor
struct ProfilePaneHeadingGalleryTests {
    /// A pushed title moves past its Back button while Close stays in the same glass circle.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func profileTitleKeepsRoomForItsAvailableNavigation(pushed: Bool, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let title = NSTextField(labelWithString: "")
        let colours = DetailsGalleryPictures.palette(appearance)
        title.textColor = colours.ink
        let back = DetailsGalleryPictures.button("‹", ink: colours.ink)
        let close = DetailsGalleryPictures.button("×", ink: colours.ink)
        let header = ProfilePaneHeading(
            heading: title, back: back, close: close, contextLink: NSButton(), contextLabel: NSTextField(labelWithString: ""), contextKind: NSImageView())
        let size = CGSize(width: 370, height: 44)

        // Act
        header.showTitle(pushed ? "Shared conversations" : "Profile", canGoBack: pushed)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            DetailsGalleryPictures.card(header, size: size, appearance: appearance)
        })
        try DetailsGalleryPictures.write(bitmap, named: "profile-title-\(pushed ? "pushed" : "root")", appearance: appearance)
        let closeTarget = close.convert(close.bounds, to: header)

        // Assert
        #expect(bitmap.pixelsHigh == 88)
        #expect(closeTarget == CGRect(x: 330, y: 8, width: 28, height: 28))
        #expect(back.isHidden != pushed)
        #expect(title.frame.minX == (pushed ? 40 : 16))
        #expect(abs(title.frame.midY - 22) < 0.5)
        #expect(title.frame.maxX <= closeTarget.minX - 16)
    }

    /// With a conversation, the name and kind fill a 34 pt row and the last point draws its rule.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func conversationContextKeepsItsRuleAndAvailableLink(canLink: Bool, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let title = NSTextField(labelWithString: "")
        let colours = DetailsGalleryPictures.palette(appearance)
        title.textColor = colours.ink
        let link = DetailsGalleryPictures.button("", ink: colours.ink)
        let label = NSTextField(labelWithString: "")
        label.textColor = colours.ink
        let glyph = NSImageView()
        let close = DetailsGalleryPictures.button("×", ink: colours.ink)
        let header = ProfilePaneHeading(heading: title, back: NSButton(), close: close, contextLink: link, contextLabel: label, contextKind: glyph)
        let room = "A conversation title long enough to be clipped at the minimum width of the profile panel"
        let image = NSImage(systemSymbolName: "bubble.left", accessibilityDescription: nil)
        header.setRuleColour(colours.rule)
        glyph.contentTintColor = colours.ink

        // Act
        header.showTitle("Profile", canGoBack: false)
        header.showContext(room, kind: image, canLink: canLink)
        let size = CGSize(width: 320, height: header.height)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            DetailsGalleryPictures.card(header, size: size, appearance: appearance)
        })
        try DetailsGalleryPictures.write(bitmap, named: "profile-context-\(canLink ? "link" : "label")", appearance: appearance)
        let name: NSView = canLink ? link : label

        // Assert
        #expect(bitmap.pixelsHigh == 156)
        #expect(link.isHidden != canLink && label.isHidden == canLink)
        #expect(!glyph.isHidden && glyph.image != nil)
        #expect(glyph.frame == CGRect(x: 16, y: 55, width: 12, height: 12))
        #expect(name.frame.minX == 34 && name.frame.maxX <= 304)
        #expect((name as? NSControl)?.lineBreakMode == .byTruncatingTail)
        #expect(name.frame.midY == 61)
        #expect(!header.contextRule.isHidden)
        #expect(header.contextRule.frame == CGRect(x: 0, y: 77, width: 320, height: 1))
    }
}
