import AppKit
import FabricComponents
import Testing

@MainActor
struct SidebarVerdictGalleryTests {
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theFooterHasARuleAndFinishesBeforeANewSection(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let edge = SidebarFooterEdge { _ in .labelColor }

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 200, height: 1), appearance: appearance) { _ in edge })

        // Assert
        #expect(bitmap.pixelsHigh == 2)
        #expect((bitmap.colorAt(x: 10, y: 0)?.alphaComponent ?? 0) > 0)
        #expect(SidebarFooterEdge.reserve == 9)
        #expect(SidebarFooterEdge.initialHeight(137, section: 128...184) == 128)
        #expect(SidebarFooterEdge.initialHeight(184, section: 128...184) == 184)
        #expect(SidebarFooterEdge.initialHeight(110, section: nil) == 110)
    }

    @Test(arguments: ComponentGalleryAppearance.allCases, [true, false])
    func theEmptyScopeStartsBelowTheHeaderAndOnlyOffersAnAvailableCommand(appearance: ComponentGalleryAppearance, mayBrowse: Bool) throws {
        // Arrange
        let heading = NSAttributedString(string: "No Conversations in Club", attributes: [.font: NSFont.systemFont(ofSize: 13)])
        var opened = 0
        let command = SidebarEmptyFilterView.Command(
            title: NSAttributedString(string: "+ 4 more conversations to join"), kind: .joinableRooms) { opened += 1 }
        let status = SidebarEmptyFilterView(
            heading: heading, command: mayBrowse ? command : nil, buttonAppearance: NSAppearance(named: appearance.appearance))

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 200, height: 160), appearance: appearance) { _ in status })
        try RowsGalleryArtifact.write(bitmap, named: mayBrowse ? "empty-scope-browse" : "empty-scope", appearance: appearance)
        let label = try #require(status.subviews.compactMap { $0 as? NSTextField }.first)

        // Assert
        #expect(label.frame.minY == 24)
        #expect(GalleryInk.bands(of: label) == 1)
        #expect(GalleryInk.trailingExtent(of: label) >= label.frame.width - 12)
        #expect(status.accessibilityLabel() == heading.string)
        if mayBrowse {
            let button = try #require(status.button)
            #expect(button.title == command.title.string)
            #expect(button.frame.minY > label.frame.maxY)
            #expect(button.frame.maxX <= 176)
            button.performClick(nil)
            #expect(opened == 1)
        } else {
            #expect(status.button == nil)
        }
    }

    /// A list whose first read failed says so in the rows' place with Try Again, which reads it again; the sentence
    /// wraps inside the column and the button sits under it.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func aFailedFirstReadSaysSoWithTryAgain(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let heading = NSAttributedString(string: "Conversations couldn't be loaded.", attributes: [.font: NSFont.systemFont(ofSize: 13)])
        var retried = 0
        let command = SidebarEmptyFilterView.Command(pushTitle: "Try Again") { retried += 1 }
        let status = SidebarEmptyFilterView(
            heading: heading, command: command, buttonAppearance: NSAppearance(named: appearance.appearance), wrapsHeading: true)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 200, height: 160), appearance: appearance) { _ in status })
        try RowsGalleryArtifact.write(bitmap, named: "list-read-failed", appearance: appearance)
        let label = try #require(status.subviews.compactMap { $0 as? NSTextField }.first)
        let button = try #require(status.button)
        button.performClick(nil)

        // Assert
        #expect(status.accessibilityLabel() == heading.string)
        #expect(label.frame.minY == 24 && label.frame.maxX <= 188)
        #expect(button.title == "Try Again" && button.frame.minY > label.frame.maxY && button.frame.maxX <= 176)
        #expect(retried == 1)
    }
}
