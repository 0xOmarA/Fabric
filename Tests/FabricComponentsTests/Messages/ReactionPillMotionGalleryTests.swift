import AppKit
import FabricComponents
import Testing

/// C49 motion on the native capsule face, where the resting geometry is already placed.
@MainActor
struct ReactionPillMotionGalleryTests {
    /// The 24 pt capsule settles from 0.9 while its count rolls up four points in the same 150 ms.
    @Test func newPillScalesAndRollsOnlyItsCount() throws {
        // Arrange
        let face = Self.face()
        let frame = face.frame

        // Act
        face.animateChange(seconds: 0.15, reduceMotion: false)

        // Assert
        let scale = try #require(face.layer?.animation(forKey: "transform.scale") as? CABasicAnimation)
        let count = try #require(face.countAnimation as? CABasicAnimation)
        #expect((scale.fromValue as? NSNumber)?.doubleValue == 0.9)
        #expect((count.fromValue as? NSNumber)?.doubleValue == 4)
        #expect((count.toValue as? NSNumber)?.doubleValue == 0)
        #expect(scale.duration == 0.15)
        #expect(count.duration == 0.15)
        #expect(face.frame == frame)
        #expect(face.frame.height == 24)
    }

    /// Reduced Motion uses the same duration without scaling the capsule or moving its count.
    @Test func reduceMotionUsesOnlyTheQuickFade() throws {
        // Arrange
        let face = Self.face()

        // Act
        face.animateChange(seconds: 0.15, reduceMotion: true)

        // Assert
        let keys = face.layer?.animationKeys() ?? []
        let opacity = try #require(face.layer?.animation(forKey: "opacity") as? CABasicAnimation)
        #expect(keys == ["opacity"])
        #expect(opacity.duration == 0.15)
        #expect((opacity.fromValue as? NSNumber)?.doubleValue == 0)
        #expect(face.countAnimation == nil)
    }

    /// Samples the authored starting pose and the fade-only alternative beside the settled capsule.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func motionSamplesKeepTheSameVisualLane(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 192, height: 42)
        let bounds = CGRect(origin: .zero, size: size)
        let settled = Self.face()
        let arrival = Self.face()
        let fading = Self.face()

        // Act
        let count = try #require(arrival.subviews.first)
        let home = settled.frame.size
        let startScale = ReactionPillView.startScale
        settled.frame.origin = CGPoint(x: (64 - home.width) / 2, y: 9)
        arrival.frame = CGRect(
            x: 64 + (64 - home.width * startScale) / 2, y: 9 + (home.height - home.height * startScale) / 2,
            width: home.width * startScale, height: home.height * startScale)
        arrival.bounds = CGRect(origin: .zero, size: home)
        count.frame.origin.y += ReactionPillView.countRise
        fading.frame.origin = CGPoint(x: 128 + (64 - home.width) / 2, y: 9)
        fading.alphaValue = 0.45
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            let panel = MessageGalleryPictures.panel(bounds)
            [settled, arrival, fading].forEach { panel.addSubview($0) }
            return panel
        })

        // Assert
        try MessageGalleryPictures.save(bitmap, as: "reaction-motion-\(appearance)")
        #expect(abs(arrival.frame.height - 21.6) < 0.01)
        #expect(settled.frame.height == 24 && fading.frame.height == 24)
        #expect(count.frame.minY == 4 && fading.alphaValue == 0.45)
    }

    /// A selected capsule with placed text and a stationary native hit rectangle.
    private static func face() -> ReactionPillView {
        let face = ReactionPillView(selected: true, pending: false) { _ in
            ReactionPillPalette(fill: .textBackgroundColor, edge: .labelColor, count: .labelColor)
        }
        let strip = ReactionLayout(
            labels: [ReactionLabel(emoji: "🙂", count: "4")], width: 236,
            metrics: ReactionLayoutMetrics(height: 24, addWidth: 32, gap: 4, padding: 6),
            emojiFont: .systemFont(ofSize: 15), countFont: .monospacedDigitSystemFont(ofSize: 12, weight: .regular))
        if let first = strip.pills.first {
            face.frame = first.frame
            face.show(first)
        }
        return face
    }
}
