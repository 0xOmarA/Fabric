import AppKit
import FabricComponents
import FabricCore
import Testing

/// The panel and pushed profile share their picture and gated action rows.
@MainActor
struct ProfileDocumentGalleryTests {
    /// The profile fits the measured photo and leaves the same reserved width when a lone action appears.
    @Test(arguments: [260.0, 400.0], ComponentGalleryAppearance.allCases)
    func profileDocumentFitsItsPictureAndActions(width: Double, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let photo = PersonPictureView(size: .profile(availableWidth: 0))
        photo.show(.generated(try UserId("@mara:example.org")))
        let name = NSTextField(labelWithString: "Mara")
        let email = NSTextField(labelWithString: "@mara:example.org")
        let presence = NSTextField(labelWithString: "Online")
        let localTime = NSTextField(labelWithString: "4:26 PM local time")
        let profile = ProfileDocument(
            inset: 20, photo: photo, name: name, userID: email, presence: presence,
            status: NSTextField(labelWithString: ""), localTime: localTime,
            serverStatus: NSTextField(labelWithString: ""))
        let clock = profile.clock
        clock.contentTintColor = .secondaryLabelColor
        profile.serverStatus.isHidden = true
        profile.showPresence(.online, online: .systemGreen, away: .secondaryLabelColor)
        let primary = NSButton(title: "Message", target: nil, action: nil)
        let more = NSButton()
        more.title = ""
        more.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "More")
        more.imagePosition = .imageOnly
        profile.addSubview(primary)
        profile.addSubview(more)
        profile.actionSlots = [.init(primary, overflow: false), .init(more, overflow: true)]
        let cards = (0..<2).map { _ in
            DetailsSection(
                caption: nil, rows: [.init(NSView()) { _ in 54 }], edgeLayer: CALayer(),
                placeEdge: { _, _, _, _ in })
        }
        cards.forEach(profile.addSubview)
        profile.sections = cards

        // Act
        let height = profile.layoutProfile(width: width, apply: false)
        let size = CGSize(width: width, height: height)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            _ = profile.layoutProfile(width: width, apply: true)
            return profile
        })

        try DetailsGalleryPictures.write(bitmap, named: "profile-document-clock-\(Int(width))", appearance: appearance)

        // Assert
        #expect(bitmap.pixelsWide == Int(width * 2))
        #expect(photo.frame.size == CGSize(width: width == 260 ? 220 : 240, height: width == 260 ? 220 : 240))
        #expect(photo.frame.origin == CGPoint(x: 20, y: 16))
        #expect(name.frame.minY - photo.frame.maxY == 16)
        #expect(clock.frame.size == CGSize(width: 12, height: 12))
        #expect(clock.image?.size == clock.frame.size)
        #expect(localTime.frame.minX == presence.frame.minX)
        #expect(localTime.frame.minX - clock.frame.maxX == 8)
        #expect(name.frame.minX == primary.frame.minX && primary.frame.minX == 20 && primary.frame.height == 30)
        #expect(more.frame.minX - primary.frame.maxX == 8 && more.frame.width == 30)
        #expect(cards[0].frame.minY - more.frame.maxY == 20)
        #expect(cards[1].frame.minY - cards[0].frame.maxY == 12)
        #expect(cards[0].frame.minX == 20 && cards[0].frame.width == width - 40)
        #expect(height - cards[1].frame.maxY == 24)
    }
}
