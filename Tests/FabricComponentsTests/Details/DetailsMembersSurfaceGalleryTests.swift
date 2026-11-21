import AppKit
import FabricComponents
import Testing

/// The Members tab aligns its lookup, read feedback and existing table content.
@MainActor
struct DetailsMembersSurfaceGalleryTests {
    /// A read state pushes the table down without shifting its search field.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func searchAndTableShareTheTabSurface(feedback: Bool, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let table = NSTableView()
        let surface = DetailsMembersSurface(inset: 28)
        let find = NSSearchField()
        let list = DetailsScrollView(rows: table)
        surface.addSubview(find)
        surface.addSubview(list)
        let size = CGSize(width: 580, height: 400)
        var stateTop: CGFloat?

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            surface.frame.size = size
            surface.fitMembers(find: find, results: list) { _, top in
                stateTop = top
                return top + (feedback ? 30 : 0)
            }
            return surface
        })

        // Assert
        #expect(bitmap.pixelsWide == 1160)
        #expect(find.frame == CGRect(x: 28, y: 347, width: 524, height: 36))
        #expect(stateTop == 61)
        #expect(list.frame == CGRect(x: 0, y: 0, width: 580, height: feedback ? 309 : 339))
        #expect(table.backgroundColor == .clear && !list.drawsBackground)
    }

    /// Add People shares the 36 pt picture column and keeps its title visible at the actual card width.
    @Test(arguments: [220.0, 580.0], ComponentGalleryAppearance.allCases)
    func invitationKeepsTheMeasuredMemberColumn(width: Double, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let label = NSTextField(labelWithString: "Add people")
        let row = DetailsMemberActionRow(inset: 28, label: label) { _ in (.controlBackgroundColor, .linkColor, .labelColor) }
        let size = CGSize(width: width, height: 60)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })
        let tile = row.subviews.first { $0 !== label }
        let glyph = tile?.subviews.first as? NSImageView

        // Assert
        #expect(bitmap.pixelsHigh == 120)
        #expect(tile?.frame == CGRect(x: 28, y: 12, width: 36, height: 36))
        #expect(tile?.layer?.cornerRadius == 8)
        #expect(glyph?.frame == CGRect(x: 8, y: 9, width: 20, height: 18))
        #expect(label.frame.minX == 76 && label.frame.midY == 30)
        #expect(glyph?.isAccessibilityElement() == false)
    }
}
