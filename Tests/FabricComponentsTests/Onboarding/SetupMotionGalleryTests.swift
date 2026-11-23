import AppKit
import FabricComponents
import QuartzCore
import Testing

/// Checks the setup page transition used by sign-in and the registration host.
@MainActor
struct SetupMotionGalleryTests {
    /// Forward and Back follow different directions at the standard time.
    @Test(arguments: ComponentGalleryAppearance.allCases, [true, false])
    func standardMotionFadesAndSlides(_ appearance: ComponentGalleryAppearance, forward: Bool) throws {
        // Arrange
        let page = ProbePage()
        page.appearance = NSAppearance(named: appearance.appearance)
        page.wantsLayer = true

        // Act
        SetupPageTransition.crossfade(on: page, direction: forward ? .forward : .backward, duration: 0.25, includeSlide: true)
        let fade = try #require(page.transitions.animations[SetupPageTransition.opacityKey] as? CATransition)
        let slide = try #require(page.transitions.animations[SetupPageTransition.positionKey] as? CABasicAnimation)

        // Assert
        #expect(fade.type == .fade && fade.duration == 0.25)
        #expect(slide.fromValue as? CGFloat == (forward ? 8 : -8))
        #expect(slide.toValue as? CGFloat == 0 && slide.isAdditive && slide.duration == fade.duration)
    }

    /// AppKit receives three six-point oscillations in the measured refusal interval.
    @Test func refusalShakesAroundTheRestingFrame() throws {
        // Arrange
        let host = ProbePage()
        host.wantsLayer = true

        // Act
        SetupPageTransition.shake(host)
        let shake = try #require(host.transitions.animations[SetupPageTransition.shakeKey] as? CAKeyframeAnimation)
        let points = shake.values?.compactMap { ($0 as? NSValue)?.pointValue }.map(\.x)

        // Assert
        #expect(shake.keyPath == "position" && shake.isAdditive)
        #expect(shake.duration == 0.3)
        #expect(points == [0, -6, 6, -6, 6, -6, 6, 0])
    }

    /// Reduced motion crossfades only, even if it replaces a slide already in progress.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func reducedMotionOnlyCrossfades(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let page = ProbePage()
        page.appearance = NSAppearance(named: appearance.appearance)
        page.wantsLayer = true
        SetupPageTransition.crossfade(on: page, direction: .forward, duration: 0.25, includeSlide: true)

        // Act
        SetupPageTransition.crossfade(on: page, direction: .backward, duration: 0.15, includeSlide: false)
        let fade = try #require(page.transitions.animations[SetupPageTransition.opacityKey] as? CATransition)

        // Assert
        #expect(fade.type == .fade && fade.duration == 0.15)
        #expect(page.transitions.animations[SetupPageTransition.positionKey] == nil)
    }

    /// An unmounted page whose backing layer records the real component's submitted transitions.
    private final class ProbePage: NSView {
        /// The animations submitted by the component.
        let transitions = RecordedTransitionLayer()

        /// Gives AppKit the gallery's recorder as its backing layer.
        override func makeBackingLayer() -> CALayer { transitions }
    }

    /// Records additions and removals before Core Animation needs drawable content or a display.
    nonisolated private final class RecordedTransitionLayer: CALayer {
        /// The animations still installed by key.
        private(set) var animations: [String: CAAnimation] = [:]

        /// Retains the animation exactly as submitted by the component.
        override func add(_ animation: CAAnimation, forKey key: String?) {
            if let key {
                animations[key] = animation
            }
        }

        /// Keeps the trace of removals, including when reduced motion replaces a slide.
        override func removeAnimation(forKey key: String) {
            animations.removeValue(forKey: key)
        }
    }
}
