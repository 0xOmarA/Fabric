import AppKit
import FabricComponents
import Testing

/// The Details card and profile section's native row arrangements.
@MainActor
struct DetailsRowFaceGalleryTests {
    /// A row fits its actual control, keeping each wrapped or fixed role's measured placement.
    @Test(arguments: DetailsRowFace.Kind.allCases, ComponentGalleryAppearance.allCases)
    func detailsRowFitsItsOwnVariant(kind: DetailsRowFace.Kind, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let title = NSTextField(labelWithString: "Conversation")
        let value = NSTextField(wrappingLabelWithString: "A private conversation")
        let subtitle = NSTextField(labelWithString: "Only its members can read it")
        let photo = NSView()
        let select = NSView()
        let checkbox = NSView()
        let link = NSButton(title: "Edit", target: nil, action: nil)
        let button = NSButton(title: "Try Again", target: nil, action: nil)
        let row = DetailsRowFace(
            kind: kind, title: title, detail: kind == .label || kind == .toggle ? value : nil,
            subtitle: kind == .value ? subtitle : nil, symbol: nil, avatar: [.label, .conversation, .sharedConversation].contains(kind) ? photo : nil,
            link: link, button: button, checkbox: checkbox, select: select, maximumSelectWidth: 224, checkboxCapCentre: 6, titleLinkAscender: 10)
        let size = CGSize(width: 416, height: row.height(forWidth: 416))

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })

        // Assert
        #expect(bitmap.pixelsWide == 832)
        switch kind {
        case .label:
            #expect(photo.frame == CGRect(x: 20, y: 16, width: 48, height: 48))
            #expect(title.frame.minX == 80 && size.height == 81)
            #expect(link.frame.maxX == 396)
        case .toggle:
            #expect(checkbox.frame.minX == 22 && checkbox.frame.width == 14)
            #expect(value.frame.minX == 47 && value.frame.minY == 38)
        case .select:
            #expect(select.frame == CGRect(x: 20, y: 54, width: 224, height: 36))
            #expect(size.height == 106)
        case .value:
            #expect(size.height == 72)
            #expect(subtitle.frame.minY - title.frame.maxY == 2)
        case .note:
            #expect(title.frame.minX == 20 && title.frame.minY == 16)
        case .conversation:
            #expect(photo.frame == CGRect(x: 20, y: 6, width: 20, height: 20))
            #expect(size.height == 32 && title.frame.minX == 50)
        case .sharedConversation:
            #expect(photo.frame == CGRect(x: 20, y: 4, width: 20, height: 20))
            #expect(size.height == 28 && title.frame.minX == 48)
        case .link:
            #expect(link.frame.minX == 20 && size.height == 32)
        case .button:
            #expect(button.frame.minX == 20 && size.height == 54)
        }
    }
}
