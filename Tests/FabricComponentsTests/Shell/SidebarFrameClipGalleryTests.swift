import AppKit
import FabricComponents
import Testing

/// The shared clip follows the background's leading corners when its pane mirrors or resizes.
@MainActor
struct SidebarFrameClipGalleryTests {
    /// A child spans the clip, exposing the single shaped edge in both reading directions.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func clipTracksTheLeadingEdge(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let clip = SidebarFrameClip()
        let child = NSView(frame: CGRect(x: 0, y: 0, width: 90, height: 30))
        child.wantsLayer = true
        child.layer?.backgroundColor = NSColor.systemBlue.cgColor
        child.autoresizingMask = [.width, .height]
        clip.addSubview(child)
        clip.outline = { bounds, leftToRight in
            let leading = leftToRight ? bounds.minX : bounds.maxX
            let trailing = leftToRight ? bounds.maxX : bounds.minX
            let path = CGMutablePath()
            path.move(to: CGPoint(x: leading, y: bounds.maxY))
            path.addArc(
                tangent1End: CGPoint(x: leading, y: bounds.minY),
                tangent2End: CGPoint(x: trailing, y: bounds.minY), radius: 12)
            path.addLine(to: CGPoint(x: trailing, y: bounds.minY))
            path.addLine(to: CGPoint(x: trailing, y: bounds.maxY))
            path.closeSubpath()
            return path
        }

        // Act
        clip.userInterfaceLayoutDirection = .leftToRight
        let leftBitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 90, height: 30), appearance: appearance) { _ in clip })
        try FrameGalleryPicture.write(leftBitmap, named: "sidebar-clip-left-\(appearance)")
        let mask = try #require(clip.layer?.mask as? CAShapeLayer)
        let left = try #require(mask.path)
        clip.userInterfaceLayoutDirection = .rightToLeft
        let rightBitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 120, height: 44), appearance: appearance) { _ in clip })
        try FrameGalleryPicture.write(rightBitmap, named: "sidebar-clip-right-\(appearance)")
        let right = try #require(mask.path)

        // Assert
        #expect(!left.contains(CGPoint(x: 1, y: 29)) && left.contains(CGPoint(x: 1, y: 1)))
        #expect(right.contains(CGPoint(x: 1, y: 43)) && !right.contains(CGPoint(x: 119, y: 43)))
        #expect(mask.frame.size == CGSize(width: 120, height: 44))
        #expect(clip.subviews.contains { $0 === child })
    }
}
