import AppKit
import FabricComponents
import Testing

/// An area lending its clicks to one control (a rail tab's tile and its label share one click target).
@MainActor
struct ControlClickReachGalleryTests {
    /// Mistake: the area keeps the click itself, lends it to a hidden or disabled control, draws, or speaks.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func aClickInTheAreaReachesItsControlOnlyWhileItCanTakeIt(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        _ = NSApplication.shared
        let control = NSButton(title: "Home", target: nil, action: nil)
        control.frame = NSRect(x: 16, y: 40, width: 40, height: 40)
        let reach = ControlClickReach()
        reach.control = control
        reach.frame = NSRect(x: 8, y: 8, width: 56, height: 76)
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 72, height: 92))
        host.addSubview(control)
        host.addSubview(reach)
        let label = NSPoint(x: 36, y: 20)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: host.frame.size, appearance: appearance) { _ in host })
        try FrameGalleryPicture.write(bitmap, named: "control-click-reach-\(appearance)")
        let shown = reach.hitTest(label)
        let outside = reach.hitTest(NSPoint(x: 70, y: 90))
        control.isEnabled = false
        let disabled = reach.hitTest(label)
        control.isEnabled = true
        control.isHidden = true
        let hidden = reach.hitTest(label)

        // Assert
        #expect(shown === control)
        #expect(outside == nil && disabled == nil && hidden == nil)
        #expect(!reach.isAccessibilityElement())
    }
}
