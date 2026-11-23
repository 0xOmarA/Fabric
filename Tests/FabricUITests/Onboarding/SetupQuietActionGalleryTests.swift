import AppKit
import FabricComponents
@testable import FabricUI
import Testing

/// Back and Skip share their native hit target, focus mask and hover or press plate.
@MainActor
struct SetupQuietActionGalleryTests {
    /// The title keeps its natural position while the measured overhang becomes part of the native action.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func quietActionBindsTheWholePlate(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let button = SetupQuietButton(title: "Back", contrast: appearance.increasedContrast ? .increased : .standard)
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 80))
        root.addSubview(button)
        let titleFrame = CGRect(origin: CGPoint(x: 60, y: 20), size: button.titleSize)
        var pointer: [PointerShape] = []
        button.pointerCursor.show = { pointer.append($0) }
        button.place(titleFrame: titleFrame)
        let point = CGPoint(x: titleFrame.minX - 5, y: titleFrame.midY)

        // Act
        let rest = root.hitTest(point)
        let restingImage = try #require(ComponentGallery.bitmap(size: root.bounds.size, appearance: appearance) { _ in root })
        button.pointerHoverChanged(true)
        let hovered = root.hitTest(point)
        let hoverImage = try #require(ComponentGallery.bitmap(size: root.bounds.size, appearance: appearance) { _ in root })
        button.highlight(true)
        let pressed = root.hitTest(point)
        let pressImage = try #require(ComponentGallery.bitmap(size: root.bounds.size, appearance: appearance) { _ in root })
        button.highlight(false)
        button.pointerHoverChanged(false)
        try SetupGalleryImage.write(restingImage, named: "quiet-resting-\(appearance)")
        try SetupGalleryImage.write(hoverImage, named: "quiet-hovered-\(appearance)")
        try SetupGalleryImage.write(pressImage, named: "quiet-pressed-\(appearance)")

        // Assert
        #expect(!titleFrame.contains(point))
        #expect(rest === button && hovered === button && pressed === button)
        #expect(button.frame == titleFrame.insetBy(dx: -10, dy: -4))
        #expect(button.plateView.frame == button.frame && button.focusRingMaskBounds == button.bounds)
        #expect(pointer == [.pointingHand, .arrow])
    }
}
