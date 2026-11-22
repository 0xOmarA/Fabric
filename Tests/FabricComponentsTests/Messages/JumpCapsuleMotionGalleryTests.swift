import AppKit
import FabricComponents
import FabricTestTime
import Testing

/// Transcript jump pills retain their measured separation until a disappearing capsule is gone.
@MainActor
struct JumpCapsuleMotionGalleryTests {
    /// B-34 keeps the remaining destination usable and in place during the 150 ms removal.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func aDepartingCapsuleKeepsTheSurvivorInPlaceUntilItsFadeEnds(appearance: ComponentGalleryAppearance) async throws {
        // Arrange
        let bounds = CGRect(x: 0, y: 0, width: 360, height: 56)
        let host = MessageGalleryPictures.panel(bounds)
        host.contentViewMargins = .zero
        let unread = Self.capsule("3 new messages", icon: "arrow.up", appearance: appearance)
        let mention = Self.capsule("2", icon: "at", appearance: appearance)
        let clock = ManualClock()
        let deadline = clock.now.advanced(by: .milliseconds(150))
        let completed = AsyncStream<Bool>.makeStream()
        var phases = completed.stream.makeAsyncIterator()
        func place() {
            let visible = [unread, mention].filter { !$0.isHidden }
            let frames = TranscriptOverlayMetrics.jumpFrames(
                sizes: visible.map(\.intrinsicContentSize), in: host.bounds, top: 8, flipped: host.isFlipped)
            for (pill, frame) in zip(visible, frames) { pill.frame = frame }
        }

        // Act
        unread.offer(in: host, fade: 0)
        mention.offer(in: host, fade: 0.15)
        place()
        let entering = try #require(mention.layer?.animation(forKey: "jump-capsule-opacity") as? CABasicAnimation)
        let before = mention.frame
        let retiredFrame = unread.frame
        unread.withdraw(fade: 0.15, wait: { try await clock.sleep(until: deadline, tolerance: nil) }) {
            place()
            completed.continuation.yield(true)
            completed.continuation.finish()
        }
        let leaving = try #require(unread.layer?.animation(forKey: "jump-capsule-opacity") as? CABasicAnimation)
        await clock.sleepers(atLeast: 1)
        await clock.advance(by: .milliseconds(149))
        place()
        let held = (!unread.isHidden, unread.isOffered, mention.isOffered, mention.frame, mention.frame.minX - unread.frame.maxX)
        let hit = unread.hitTest(CGPoint(x: retiredFrame.midX, y: retiredFrame.midY))
        await clock.advance(by: .milliseconds(1))
        let ended = await phases.next()
        let bitmap = try #require(ComponentGallery.bitmap(size: bounds.size, appearance: appearance) { _ in
            let panel = MessageGalleryPictures.panel(bounds, fill: .underPageBackgroundColor)
            panel.contentViewMargins = .zero
            let exiting = Self.capsule("3 new messages", icon: "arrow.up", appearance: appearance)
            let remaining = Self.capsule("2", icon: "at", appearance: appearance)
            exiting.frame = retiredFrame
            exiting.alphaValue = 0.40
            remaining.frame = before
            panel.addSubview(exiting)
            panel.addSubview(remaining)
            return panel
        })

        // Assert
        try MessageGalleryPictures.save(bitmap, as: "jump-capsule-fading-\(appearance)")
        #expect(entering.duration == 0.15 && leaving.duration == 0.15)
        #expect((entering.fromValue as? Double) == 0 && (leaving.toValue as? Double) == 0)
        #expect(held.0 && !held.1 && held.2 && held.3 == before && held.4 == 8 && hit == nil)
        #expect(ended == true && unread.isHidden && !unread.isDescendant(of: host))
        #expect(abs(mention.frame.midX - host.bounds.midX) <= 0.5 && mention.frame != before)
    }

    /// A labelled native jump with an opaque fallback suitable for offscreen capture.
    private static func capsule(_ title: String, icon: String, appearance: ComponentGalleryAppearance) -> GlassJumpCapsule {
        let capsule = GlassJumpCapsule(font: .systemFont(ofSize: 13), height: 28, symbolPosition: .trailing)
        capsule.appearance = NSAppearance(named: appearance.appearance)
        let symbol = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?.withSymbolConfiguration(
            .init(pointSize: 12, weight: .semibold))
        capsule.effectiveAppearance.performAsCurrentDrawingAppearance {
            capsule.show(text: title, symbol: symbol, spoken: title, toolTip: title, ink: .labelColor, fill: .windowBackgroundColor)
        }
        return capsule
    }
}
