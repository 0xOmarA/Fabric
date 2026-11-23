import AppKit
import FabricComponents
import Testing

/// The thread holds open a reply area before an editor can appear, then fits its measured first screen.
@MainActor
struct ThreadReplyPlacementGalleryTests {
    /// A waiting editor is absent for the root-only frame and the gallery's delayed placeholder.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func pendingRepliesReserveTheSpaceAboveAnUnreachableEditor(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 320, height: 500)
        let placement = ThreadReplyPlacement(size: size, editorHeight: 100, gap: 10, rowsHeight: 72, preparing: true)
        let host = NSView(frame: CGRect(origin: .zero, size: size))
        let root = NSView(frame: placement.transcript)
        let editor = NSButton(frame: placement.editor)
        editor.title = "Reply…"
        let skeleton = NSView(frame: placement.placeholder)
        root.wantsLayer = true
        skeleton.wantsLayer = true
        root.layer?.backgroundColor = NSColor.labelColor.cgColor
        skeleton.layer?.backgroundColor = NSColor.tertiaryLabelColor.cgColor
        host.addSubview(root)
        host.addSubview(skeleton)
        host.addSubview(editor)

        // Act
        editor.isHidden = !placement.showsEditor
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
        try DetailsGalleryPictures.write(bitmap, named: "thread-awaiting-replies", appearance: appearance)

        // Assert
        #expect(bitmap.pixelsWide == 640)
        #expect(editor.isHidden)
        #expect(root.frame == CGRect(x: 0, y: 428, width: 320, height: 72))
        #expect(skeleton.frame == CGRect(x: 0, y: 110, width: 320, height: 318))
        #expect(skeleton.frame.maxY == root.frame.minY)
    }

    /// Short and overflowing threads reveal a composer one gap below the measured rows.
    @Test(arguments: [250.0, 420.0], ComponentGalleryAppearance.allCases)
    func preparedRowsPlaceTheVisibleEditorAtItsFinalGap(rows: Double, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 320, height: 500)
        let placement = ThreadReplyPlacement(size: size, editorHeight: 100, gap: 10, rowsHeight: rows, preparing: false)
        let host = NSView(frame: CGRect(origin: .zero, size: size))
        let transcript = NSView(frame: placement.transcript)
        let editor = NSButton(frame: placement.editor)
        editor.title = "Reply…"
        host.addSubview(transcript)
        host.addSubview(editor)

        // Act
        editor.isHidden = !placement.showsEditor
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
        try DetailsGalleryPictures.write(bitmap, named: "thread-prepared-replies-\(Int(rows))", appearance: appearance)

        // Assert
        #expect(bitmap.pixelsHigh == 1000)
        #expect(!editor.isHidden)
        #expect(editor.frame.minY == (rows == 250 ? 140 : 0))
        #expect(editor.frame.maxY + 10 == transcript.frame.minY)
        #expect(transcript.frame.maxY == 500)
    }
}
