import AppKit
import FabricComponents
import Testing

/// The profile action leaves its transcript label legible in each pointer state.
@MainActor
struct MessageProfileActionGalleryTests {
    /// Hover and press follow the same rounded outline and leave the native action reachable.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func profileActionRendersItsNativeStates(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 150, height: 52)
        let canvas = CGRect(origin: .zero, size: size)
        let host = NSView(frame: canvas)
        let frame = CGRect(x: 16, y: 12, width: 118, height: 28)
        let backdrop = MessageGalleryPictures.panel(canvas)
        let plate = MessageGalleryPictures.panel(frame, radius: MessageProfileAction.cornerRadius, edge: true)
        let label = NSTextField(labelWithString: "View Profile")
        label.alignment = .center
        let textHeight = label.fittingSize.height
        label.frame = CGRect(x: frame.minX, y: frame.midY - textHeight / 2, width: frame.width, height: textHeight)
        let action = MessageProfileAction(frame: frame) { .labelColor.withAlphaComponent(0.12) }
        for view in [backdrop, plate, label, action] as [NSView] { host.addSubview(view) }

        // Act
        let resting = action.look
        action.showHover(true)
        let hovered = action.look
        let hoverImage = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
        try GalleryOutput.composer.save(hoverImage, as: "message-profile-hover-\(appearance)")
        action.isHighlighted = true
        let pressed = action.look
        let pressImage = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
        try GalleryOutput.composer.save(pressImage, as: "message-profile-pressed-\(appearance)")
        let hit = host.hitTest(CGPoint(x: frame.midX, y: frame.midY))
        action.isHighlighted = false
        action.showHover(false)

        // Assert
        #expect(resting == .resting && hovered == .hovered && pressed == .pressed)
        #expect(hit === action && action.look == .resting)
        #expect(action.focusRingType == .exterior && action.focusRingMaskBounds == action.bounds)
    }
}
