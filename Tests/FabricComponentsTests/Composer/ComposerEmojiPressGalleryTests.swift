import AppKit
import FabricComponents
import Testing

/// A held emoji uses its own ink before the action changes the draft.
@MainActor
struct ComposerEmojiPressGalleryTests {
    /// The 37 × 33 pt cell retains its 1 pt gutter and chooses its pressed ink over hover.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func emojiHoldDrawsBeforeRelease(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 37, height: 33)
        let idle = EmojiPressSample(state: InteractionState())
        let hovered = EmojiPressSample(state: InteractionState(isHovered: true))
        let pressed = EmojiPressSample(state: InteractionState(isHovered: true, isPressed: true))

        // Act
        let rest = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in idle })
        let over = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in hovered })
        let held = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in pressed })
        let hoverInk = try #require(over.colorAt(x: 16, y: 32)?.usingColorSpace(.sRGB))
        let heldInk = try #require(held.colorAt(x: 16, y: 32)?.usingColorSpace(.sRGB))

        // Assert
        #expect(rest.colorAt(x: 16, y: 32)?.alphaComponent == 0)
        #expect(hoverInk.redComponent > 0.8 && hoverInk.blueComponent < 0.2)
        #expect(heldInk.blueComponent > 0.8 && heldInk.redComponent < 0.2)
        #expect(held.colorAt(x: 0, y: 32)?.alphaComponent == 0)
    }
}

/// Draws the actual picker face while no window is on screen.
@MainActor
private final class EmojiPressSample: NSView {
    /// The pointer state being checked.
    private let state: InteractionState

    /// Receives one state from the gallery.
    init(state: InteractionState) {
        self.state = state
        super.init(frame: .zero)
    }

    /// The gallery constructs this view in code.
    required init?(coder: NSCoder) { nil }

    /// Paints the state around a glyph with the production component.
    override func draw(_ dirtyRect: NSRect) {
        ComposerEmojiCell.drawGlyph("😀", font: .systemFont(ofSize: 22), in: bounds, state: state, hoverInk: .red, pressInk: .blue, focusInk: .clear)
    }
}
