import AppKit
import FabricComponents
import Testing

/// The sizing and native interaction of compound profile and details actions.
@MainActor
struct PillActionGalleryTests {
    /// Removing hover or press precedence, or keeping a pressed face disabled, changes the visible plate.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func compoundPillKeepsItsTargetAcrossStates(popover: Bool, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let words = NSTextField(labelWithString: "Message")
        let button = PillAction(
            placement: popover ? .profilePopover : .details, words: words, height: 28, radius: 4, outlined: true, edge: CALayer(),
            placeEdge: { _, _, _, _ in }, palette: { _, state, enabled in
                let fill: NSColor
                switch state {
                case .rest: fill = enabled ? .gray : .white
                case .hovered: fill = .green
                case .pressed: fill = .blue
                }
                return PillAction.Palette(fill: fill, text: .labelColor, glyph: .labelColor, outline: nil)
            })
        let glyph = NSImage(size: CGSize(width: 16, height: 16))
        button.showPill(title: "Message", image: glyph, width: 16, menuImage: popover ? nil : glyph)
        let size = CGSize(width: 148, height: 28)

        // Act
        let rest = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in button })
        let restingTitle = words.frame
        let restingFill = button.layer?.backgroundColor
        button.setPillHovered(true)
        let hovered = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in button })
        let hoverFill = button.layer?.backgroundColor
        button.highlight(true)
        let pressed = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in button })
        let pressFill = button.layer?.backgroundColor
        button.isEnabled = false
        let disabled = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in button })
        let disabledFill = button.layer?.backgroundColor

        // Assert
        #expect(restingFill == NSColor.gray.cgColor)
        #expect(hoverFill == NSColor.green.cgColor)
        #expect(pressFill == NSColor.blue.cgColor)
        #expect(disabledFill == NSColor.white.cgColor)
        #expect([rest, hovered, pressed, disabled].allSatisfy { $0.pixelsWide == 296 && $0.pixelsHigh == 56 })
        #expect(words.frame == restingTitle)
        #expect(button.pillState == .rest && button.focusRingMaskBounds.size == size)
        #expect(!button.acceptsFirstMouse(for: nil))
    }
}
