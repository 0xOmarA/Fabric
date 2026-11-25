import AppKit
import FabricComponents
import QuartzCore
import Testing

/// Checks the refused field's shake used by sign-in and the registration host; a page change has no motion of its
/// own (DECISIONS.md, Motion).
@MainActor
struct SetupMotionGalleryTests {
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
