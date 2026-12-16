import AppKit
import FabricComponents
import Testing

/// The tracked arc in sign-in status, page waits and running primary buttons.
@MainActor
struct TrackedProgressGalleryTests {
    /// The tracked ring keeps its quarter arc and stops when hidden or when motion is reduced.
    @Test(arguments: ProgressArcView.TrackedSize.allCases, ComponentGalleryAppearance.allCases)
    func trackedArcKeepsItsTrackAndWindowLifetime(_ role: ProgressArcView.TrackedSize, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let dark = appearance == .dark || appearance == .increasedDark
        let colour: NSColor = dark ? .white : .black
        let side: CGFloat = switch role {
        case .status: 12
        case .page: 16
        case .primary: 20
        }
        let size = CGSize(width: side, height: side)
        let frame = CGRect(origin: .zero, size: size)
        let view = ProgressArcView(side: role.side, variant: .tracked, animates: true, ink: { _ in colour })
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        try GalleryOutput.signIn.save(bitmap, as: "progress-\(role)-\(appearance)")
        let detached = view.shapeLayer.animation(forKey: ProgressArcView.animationKey) == nil
        window.contentView = view
        let rotation = view.shapeLayer.animation(forKey: ProgressArcView.animationKey) as? CABasicAnimation
        view.animates = false
        let reduced = view.shapeLayer.animation(forKey: ProgressArcView.animationKey) == nil
        view.animates = true
        let resumed = view.shapeLayer.animation(forKey: ProgressArcView.animationKey) != nil
        window.contentView = nil
        let stopped = view.shapeLayer.animation(forKey: ProgressArcView.animationKey) == nil
        let track = try #require(view.trackLayer)

        // Assert
        #expect(bitmap.pixelsWide == Int(side * 2))
        #expect(view.intrinsicContentSize == size)
        #expect(view.isFlipped && !view.isAccessibilityElement())
        #expect(view.shapeLayer.strokeEnd == 0.25)
        #expect(track.strokeColor?.alpha == 0.25 && view.shapeLayer.strokeColor?.alpha == 1)
        #expect(track.frame == frame && view.shapeLayer.frame == frame)
        #expect(track.path?.boundingBoxOfPath == view.shapeLayer.path?.boundingBoxOfPath)
        #expect(track.lineWidth == side / 8 && view.shapeLayer.lineWidth == side / 8)
        #expect(rotation?.duration == 0.8)
        #expect((rotation?.toValue as? CGFloat) == 2 * .pi)
        #expect(detached && reduced && resumed && stopped)
    }
}
