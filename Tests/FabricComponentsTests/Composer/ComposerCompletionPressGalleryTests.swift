import AppKit
import FabricComponents
import Testing

/// The 320 by 32 pt completion face adds a held cue without changing keyboard selection.
@MainActor
struct ComposerCompletionPressGalleryTests {
    /// A selected appearance stays clear until the pointer presses its row.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func selectedCompletionShowsAHeldFace(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 320, height: 32)
        let plate = ComposerCompletionPlate()
        let host = NSView(frame: CGRect(origin: .zero, size: size))
        plate.frame = host.bounds
        host.addSubview(plate)

        // Act
        plate.show(InteractionState(selection: .key), ink: .black, duration: 0)
        let resting = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
        plate.show(InteractionState(isPressed: true, selection: .key), ink: .black, duration: 0)
        let held = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
        plate.show(InteractionState(selection: .key), ink: .black, duration: 0)
        let cancelled = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })

        // Assert
        for column in [8, held.pixelsWide - 8] {
            let row = held.pixelsHigh / 2
            #expect(resting.colorAt(x: column, y: row)?.alphaComponent == 0)
            #expect(held.colorAt(x: column, y: row)?.alphaComponent == 1)
            #expect(cancelled.colorAt(x: column, y: row)?.alphaComponent == 0)
        }
    }
}
