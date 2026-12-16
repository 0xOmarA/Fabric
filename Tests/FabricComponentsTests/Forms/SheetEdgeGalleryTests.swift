import AppKit
import FabricComponents
import SwiftUI
import Testing

/// A sheet carries a rim along its window edge, so in dark it reads as raised over the dimmed window behind it (C-430).
@MainActor
struct SheetEdgeGalleryTests {
    /// The rim's colour lies on the sheet's outer edge; one point further in is the sheet's own surface.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theRimRunsAlongTheEdge(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let sheet = SheetShell("Block Someone", size: .standard, surface: Color(red: 0.1, green: 0.11, blue: 0.13)) {
            Text("Block Someone").font(.title2.bold())
        } close: {
            Button("×") {}
        } content: {
            Text("@name:example.org")
        } footer: {
            Button("Cancel") {}
        }
        .sheetEdge(Color(red: 1, green: 0, blue: 0), width: 1)
        let host = NSHostingView(rootView: sheet)
        let size = host.fittingSize

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
        try GalleryOutput.sheets.save(bitmap, as: "sheet-edge-\(appearance)")
        let scale = CGFloat(bitmap.pixelsWide) / size.width
        let middle = Int(size.height * scale / 2)
        let rim = try #require(bitmap.colorAt(x: 0, y: middle)?.usingColorSpace(.sRGB))
        let inside = try #require(bitmap.colorAt(x: Int(3 * scale), y: middle)?.usingColorSpace(.sRGB))

        // Assert
        #expect(rim.redComponent > 0.8 && rim.greenComponent < 0.3)
        #expect(inside.redComponent < 0.3)
    }
}
