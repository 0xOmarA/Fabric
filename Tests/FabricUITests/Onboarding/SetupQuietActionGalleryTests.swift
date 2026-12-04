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

    /// Both shipping hosts paint the same ordered gesture states over the same background.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func filesAndSetupShareTheQuietControlProgression(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let root = NSView(frame: CGRect(x: 0, y: 0, width: 280, height: 72))
        root.wantsLayer = true
        let setup = SetupQuietButton(title: "Back", contrast: appearance.increasedContrast ? .increased : .standard)
        let save = IconButton(
            symbol: SymbolUse(.squareAndArrowDown, 15), tint: .messageActionGlyph, label: "Save", shape: .messageAction, hover: .host)
        root.addSubview(setup)
        root.addSubview(save)
        setup.place(titleFrame: CGRect(origin: CGPoint(x: 64, y: 24), size: setup.titleSize))
        save.frame = CGRect(x: 186, y: 20, width: 32, height: 32)
        let native = appearance.appearance
        root.appearance = NSAppearance(named: native)
        root.layer?.backgroundColor = FabricColor.resolved(.cardBackground, in: DesignAppearance(
            root.effectiveAppearance, contrast: appearance.increasedContrast ? .increased : .standard)).color.cgColor
        let states: [(String, Bool, Bool, Bool)] = [
            ("rest", true, false, false), ("hovered", true, true, false),
            ("pressed", true, true, true), ("disabled", false, true, false),
        ]

        // Act
        var alphas: [CGFloat] = []
        for (name, enabled, hover, press) in states {
            setup.isEnabled = enabled
            save.isEnabled = enabled
            setup.pointerHoverChanged(hover)
            save.setHovered(hover, animated: false)
            setup.highlight(press)
            save.highlight(press)
            save.needsLayout = true
            let bitmap = try #require(ComponentGallery.bitmap(size: root.bounds.size, appearance: appearance) { _ in root })
            try SetupGalleryImage.write(bitmap, named: "quiet-files-and-setup-\(name)-\(native.rawValue)")
            alphas.append(setup.plateFill?.alpha ?? 0)
        }

        // Assert
        #expect(alphas[0] == 0 && alphas[1] > 0 && alphas[2] > alphas[1] && alphas[3] == 0)
        #expect(setup.focusRingMaskBounds == setup.bounds)
    }

}
