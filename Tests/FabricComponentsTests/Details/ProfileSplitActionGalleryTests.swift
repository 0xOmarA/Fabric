import AppKit
import FabricComponents
import Testing

/// A profile action fits its optional menu in the same outline.
@MainActor
struct ProfileSplitActionGalleryTests {
    /// The 24 pt menu vanishes when the primary is the whole action.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func splitActionFitsTwoSegmentsOnlyWhenAvailable(hasMenu: Bool, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let primary = NSButton(title: "Call", target: nil, action: nil)
        let menu = NSButton(title: "Options", target: nil, action: nil)
        let split = ProfileSplitAction(primary: primary, menu: menu, edge: CALayer(), placeEdge: { _, _, _, _ in }) { _ in
            (fill: .windowBackgroundColor, outline: .separatorColor)
        }
        let size = CGSize(width: 140, height: 30)
        menu.isHidden = !hasMenu

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in split })
        let divider = try #require(split.layer?.sublayers?.first)

        // Assert
        #expect(bitmap.pixelsHigh == 60)
        #expect(split.layer?.cornerRadius == 8)
        #expect(primary.frame == CGRect(x: 0, y: 0, width: hasMenu ? 116 : 140, height: 30))
        #expect(divider.isHidden != hasMenu)
        #expect(menu.frame.width == (hasMenu ? 24 : 0))
    }
}
