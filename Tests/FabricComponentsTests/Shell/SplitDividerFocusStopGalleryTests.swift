import AppKit
import FabricComponents
import Testing

/// A split divider's keyboard stop: a named splitter that takes the keyboard while shown, passes every press to the
/// split view, keeps its focus ring inside its gutter and lets its host handle keys first.
@MainActor
struct SplitDividerFocusStopGalleryTests {
    /// Mistake: a stop that swallows presses, takes the keyboard while hidden, draws its ring outside its gutter, or
    /// lets a handled key reach the responder chain.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theStopIsAKeyboardOnlySplitterInItsGutter(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        _ = NSApplication.shared
        let stop = SplitDividerFocusStop(label: "Sidebar divider")
        stop.frame = NSRect(x: 40, y: 0, width: 8, height: 120)
        var heard: [UInt16] = []
        stop.keyHandler = { event in
            heard.append(event.keyCode)
            return true
        }
        let tab = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: "\t",
            charactersIgnoringModifiers: "\t", isARepeat: false, keyCode: 48))

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 88, height: 120), appearance: appearance) { _ in
            let pane = NSView()
            pane.addSubview(stop)
            return pane
        })
        try FrameGalleryPicture.write(bitmap, named: "split-divider-stop-\(appearance)")
        let shownTakesKeyboard = stop.acceptsFirstResponder
        stop.isHidden = true
        let hiddenTakesKeyboard = stop.acceptsFirstResponder
        stop.isHidden = false
        stop.keyDown(with: tab)

        // Assert
        #expect(stop.accessibilityRole() == .splitter)
        #expect(stop.accessibilityLabel() == "Sidebar divider")
        #expect(stop.hitTest(NSPoint(x: 44, y: 60)) == nil)
        #expect(shownTakesKeyboard && !hiddenTakesKeyboard)
        #expect(stop.focusRingMaskBounds == stop.bounds.insetBy(dx: 1, dy: 1))
        #expect(heard == [48])
    }
}
