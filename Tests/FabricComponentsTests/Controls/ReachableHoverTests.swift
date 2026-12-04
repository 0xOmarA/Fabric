import AppKit
import FabricComponents
import Testing

/// An overlay revokes hover before its first frame and revealing the control uses the measured fill fade.
@MainActor
struct ReachableHoverTests {
    /// The model clears the obscured face at once, then fades the same control back in at 150 ms.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func stationaryHoverClearsUnderACoverAndReturnsOnReveal(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let face = NSView(frame: CGRect(x: 0, y: 0, width: 32, height: 20))
        face.wantsLayer = true
        let layer = try #require(face.layer)
        let state = ReachableHover()
        let draw: (Bool) -> Void = { layer.backgroundColor = $0 ? NSColor.blue.cgColor : nil }

        // Act
        state.update(reachable: true, fade: 0.15, layer: layer, change: draw)
        state.update(reachable: false, invalidateCoveredLook: true, fade: 0.15, layer: layer, change: draw)
        let covered = try #require(ComponentGallery.bitmap(size: face.bounds.size, appearance: appearance) { _ in face })
        let didPaintUnderCover = state.isHovered || layer.backgroundColor != nil || layer.animation(forKey: ReachableHover.animationKey) != nil
        state.update(reachable: true, invalidateCoveredLook: true, fade: 0.15, layer: layer, change: draw)
        let fade = layer.animation(forKey: ReachableHover.animationKey) as? CABasicAnimation
        let coverAlpha = covered.colorAt(x: covered.pixelsWide / 2, y: covered.pixelsHigh / 2)?.alphaComponent

        // Assert
        #expect(!didPaintUnderCover && coverAlpha == 0)
        #expect(state.isHovered && layer.backgroundColor == NSColor.blue.cgColor)
        #expect(fade?.duration == 0.15 && fade?.keyPath == "backgroundColor")
    }

    /// Ink-only controls use the same transition when a stationary pointer reaches them.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func inkOnlyHoverFadesOnRevealAndClearsUnderCover(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let ink = NSTextField(labelWithString: "Files")
        ink.wantsLayer = true
        let layer = try #require(ink.layer)
        let state = ReachableHover()
        let draw: (Bool) -> Void = { ink.textColor = $0 ? .blue : .gray }
        draw(false)
        let size = ink.fittingSize
        let resting = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in ink })

        // Act
        state.update(reachable: true, fade: 0.15, layer: layer, fadeContents: true, change: draw)
        let fade = layer.animation(forKey: ReachableHover.contentsAnimationKey) as? CATransition
        let hovered = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in ink })
        state.update(reachable: false, invalidateCoveredLook: true, fade: 0.15, layer: layer, fadeContents: true, change: draw)
        let covered = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in ink })

        // Assert
        #expect(fade?.duration == 0.15 && fade?.type == .fade)
        #expect(hovered.tiffRepresentation != resting.tiffRepresentation)
        #expect(covered.tiffRepresentation == resting.tiffRepresentation)
        #expect(!state.isHovered && layer.animation(forKey: ReachableHover.contentsAnimationKey) == nil)
    }

    /// Every hover fade (the plate's colour, an ink-only control's contents, the icon button's own) draws the look it
    /// fades from until it begins: the window server composed a frame before a fade's begin time and drew the whole
    /// hover plate in it, then the fade from nothing (Lens rounds 3 to 5, 2026-12-05).
    @Test func everyHoverFadeDrawsTheLookItFadesFromUntilItBegins() throws {
        // Arrange
        let face = NSView(frame: CGRect(x: 0, y: 0, width: 32, height: 20))
        face.wantsLayer = true
        let faceLayer = try #require(face.layer)
        let ink = NSTextField(labelWithString: "Files")
        ink.wantsLayer = true
        let inkLayer = try #require(ink.layer)
        let button = IconButtonView(
            image: NSImage(systemSymbolName: "bell", accessibilityDescription: nil), label: "Notifications", shape: .header,
            colours: IconButtonColours(ink: .labelColor, hover: .quaternaryLabelColor))
        button.wantsLayer = true

        // Act
        ReachableHover().update(reachable: true, fade: 0.15, layer: faceLayer) { faceLayer.backgroundColor = $0 ? NSColor.blue.cgColor : nil }
        ReachableHover().update(reachable: true, fade: 0.15, layer: inkLayer, fadeContents: true) { ink.textColor = $0 ? .blue : .gray }
        button.setHovered(true)
        let fades = [
            faceLayer.animation(forKey: ReachableHover.animationKey), inkLayer.animation(forKey: ReachableHover.contentsAnimationKey),
            button.layer?.animation(forKey: ReachableHover.contentsAnimationKey),
        ]

        // Assert
        #expect(fades.map { $0?.fillMode } == [.backwards, .backwards, .backwards])
    }
}
