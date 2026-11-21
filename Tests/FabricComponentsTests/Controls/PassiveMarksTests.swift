import AppKit
import FabricComponents
import Testing

/// The passive marks keep their measured geometry while the enclosing control supplies accessibility and activation.
@MainActor
struct PassiveMarksTests {
    /// Both typing sizes preserve the staggered motion and the still reduced-motion opacity.
    @Test(arguments: ComponentGalleryAppearance.allCases, [CGFloat(3), CGFloat(4)])
    func typingKeepsTwoPointGapsAndAStillReducedMotionMark(appearance: ComponentGalleryAppearance, diameter: CGFloat) throws {
        // Arrange
        let motion = TypingDotMotion(duration: 1.2, phases: [0, 0.2, 0.4], opacity: 0.35...1, stillOpacity: 0.6)
        let animated = TypingIndicatorView(diameter: diameter, timing: motion, isMotionReduced: false) { _ in .blue }
        let still = TypingIndicatorView(diameter: diameter, timing: motion, isMotionReduced: true) { _ in .blue }
        let size = CGSize(width: diameter == 3 ? 13 : 16, height: diameter)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in still })
        let animationOffsets = animated.dots.compactMap { ($0.animation(forKey: "opacity") as? CAKeyframeAnimation)?.timeOffset }
        let model = animated.dots.map(\.opacity)
        let paused = still.dots.map(\.opacity)

        // Assert
        #expect(still.dots.map(\.frame.minX) == [0, diameter + 2, 2 * (diameter + 2)])
        #expect(bitmap.pixelsWide == Int(size.width * 2) && bitmap.pixelsHigh == Int(diameter * 2))
        #expect(animationOffsets == [0, 0.2, 0.4])
        #expect(model.first == 1 && model == model.sorted(by: >))
        #expect(paused == [0.6, 0.6, 0.6] && still.dots.allSatisfy { $0.animation(forKey: "opacity") == nil })
        #expect(!animated.isAccessibilityElement() && !still.isAccessibilityElement())
    }

    /// The play circle fits the available area and lets the surrounding tile keep the click.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func videoPlayCapsItsCircleAndLetsTheTileTakeTheClick(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let mark = VideoPlayMarkView(frame: .zero, image: nil) { _ in (.blue, .white) }
        let area = CGRect(x: 8, y: 12, width: 60, height: 36)
        let point = CGPoint(x: 18, y: 18)

        // Act
        mark.placePlayCircle(in: area)
        let centred = mark.frame
        let bitmap = try #require(ComponentGallery.bitmap(size: centred.size, appearance: appearance) { _ in mark })
        let centre = try #require(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        let corner = try #require(bitmap.colorAt(x: 0, y: 0))

        // Assert
        #expect(centred == CGRect(x: 20, y: 12, width: 36, height: 36))
        #expect(mark.layer?.cornerRadius == 18 && centre.blueComponent > 0.95 && corner.alphaComponent == 0)
        #expect(mark.hitTest(point) == nil && !mark.isAccessibilityElement())
    }

    /// A symbol's system label stays hidden even though its cell has an image with a description.
    @Test func theGlyphAndItsCellStayOutOfTheAccessibilityTree() {
        // Arrange
        let symbol = DecorativeImageView(frame: .zero)
        let image = NSImage(size: CGSize(width: 8, height: 8))
        image.accessibilityDescription = "Unnecessary symbol name"

        // Act
        symbol.image = image

        // Assert
        #expect(!symbol.isAccessibilityElement() && symbol.cell?.isAccessibilityElement() == false)
        #expect(symbol.accessibilityLabel() == nil)
    }
}
