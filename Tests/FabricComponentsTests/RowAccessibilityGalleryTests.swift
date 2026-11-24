import AppKit
import FabricComponents
import Testing

/// Exercises a row's passive AppKit target while the row's own view handles the pointer.
@MainActor
struct RowAccessibilityGalleryTests {
    /// The same target reads its current name, disclosure and action as the row is reused.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func rowReadsAndActsThroughItsTarget(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 240, height: 36)
        let frame = CGRect(origin: .zero, size: size)
        let canvas = MessageGalleryPictures.panel(frame)
        let row = NSView(frame: frame)
        canvas.addSubview(row)
        let caption = NSTextField(labelWithString: "Design reviews")
        caption.frame = CGRect(x: 12, y: 8, width: 180, height: 20)
        row.addSubview(caption)
        let target = RowAccessibilityTarget()
        var expanded = false
        var focused = false
        target.role = .disclosureTriangle
        target.read = { "Design reviews" }
        target.expanded = { expanded }
        target.value = { expanded }
        target.focused = { focused }
        target.onFocus = { focused = $0 }
        target.press = {
            expanded.toggle()
            return true
        }

        // Act
        target.install(in: row)
        let before = target.isAccessibilityExpanded()
        target.setAccessibilityFocused(true)
        let acted = target.accessibilityPerformPress()
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in canvas })
        try MessageGalleryPictures.save(bitmap, as: "accessible-row-\(appearance)")

        // Assert
        #expect(!row.isAccessibilityElement() && target.isAccessibilityElement())
        #expect(target.frame == row.bounds)
        #expect(target.hitTest(CGPoint(x: 20, y: 10)) == nil)
        #expect(target.accessibilityRole() == .disclosureTriangle && target.accessibilityLabel() == "Design reviews")
        #expect(!before && acted && target.isAccessibilityExpanded())
        #expect(target.accessibilityValue() as? Bool == true)
        #expect(target.isAccessibilityFocused())
    }
}
