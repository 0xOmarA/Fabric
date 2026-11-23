import AppKit
import FabricComponents
import Testing

/// The document's filename and metadata use the same text measure even as the action bar appears.
@MainActor
struct FileDocumentActionLayoutTests {
    /// Draws the first line at the narrow document width in the rest and open-bar states.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func theActionBarKeepsItsReservedTextMeasure(_ showingActions: Bool, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let row = NSView(frame: CGRect(x: 0, y: 0, width: 320, height: 56))
        let name = NSTextField(labelWithString: "A longer filename stays identifiable")
        let metadata = NSTextField(labelWithString: "Aster North · Oct 12")
        let bar = NSView()
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        bar.isHidden = !showingActions
        for view in [name, metadata, bar] {
            row.addSubview(view)
        }

        // Act
        let frames = FileDocumentActionLayout.textFrames(in: row.bounds.size, leading: 56, reservedBarWidth: 136)
        let leading = FileDocumentActionLayout.barLeading(rowWidth: row.bounds.width, textLeading: 56, barWidth: 136)
        bar.frame = CGRect(x: leading, y: 8, width: 136, height: 40)
        name.frame = frames.name
        metadata.frame = frames.metadata
        let bitmap = try #require(ComponentGallery.bitmap(size: row.frame.size, appearance: appearance) { _ in row })

        // Assert
        #expect(bitmap.pixelsWide == 640)
        #expect(name.frame.width == 108)
        #expect(metadata.frame.width == name.frame.width)
        #expect(bar.frame.minX - name.frame.maxX == 8)
        #expect(bar.isHidden == !showingActions)
    }
}
