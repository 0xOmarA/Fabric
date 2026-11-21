import AppKit
import FabricComponents
import FabricStrings
import FabricUI
import Testing

/// The message box's icon buttons (every tool, formatting cell, ⋯ and ✕ is a `ComposerSymbolButton`) show Slack's hover
/// and pressed looks and the pointing hand (`composer/016`, `001`, `003`; the lead's pointer rule), read off the button's
/// rendered layer; and an attachment chip's ✕ stays in the key-view loop, shows while it has the keyboard, and takes no
/// click while invisible (DESIGN.md C56).
@MainActor
struct ComposerButtonStateTests {
    /// A 28 pt cell in a window that is never ordered on screen, its pointer shapes recorded instead of set.
    static func cell() -> (button: ComposerSymbolButton, window: NSWindow, shapes: ComposerShapeRecord) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let button = ComposerSymbolButton(symbol: SymbolUse(.bold, 16), tint: .composerGlyph, label: "Bold")
        button.frame = CGRect(x: 20, y: 20, width: 28, height: 28)
        window.contentView?.addSubview(button)
        let shapes = ComposerShapeRecord()
        button.pointerCursor.show = { shapes.shown.append($0) }
        return (button, window, shapes)
    }

    /// The colour the button's layer renders 2 pt under its top edge, in the middle, where the symbol never reaches; nil
    /// where it renders nothing.
    static func renderedFill(of button: NSView) throws -> NSColor? {
        button.needsDisplay = true
        button.displayIfNeeded()
        let layer = try #require(button.layer)
        let rep = try GalleryRenderer.blankBitmap(size: button.bounds.size)
        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        layer.render(in: context.cgContext)
        let colour = try #require(rep.colorAt(x: Int(button.bounds.width) / 2, y: 2))
        return colour.alphaComponent < 0.01 ? nil : colour.usingColorSpace(.sRGB)
    }

    /// Whether `colour` is `role` resolved in `view`'s appearance, within 2 of 255 in each channel.
    static func matches(_ colour: NSColor?, _ role: ColourRole, in view: NSView) -> Bool {
        guard let colour else {
            return false
        }
        var expected: NSColor?
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            expected = FabricColor.color(role).usingColorSpace(.sRGB)
        }
        guard let expected else {
            return false
        }
        // The layer composites over nothing, so a translucent role renders premultiplied: compare what it covers.
        let alpha = expected.alphaComponent
        return abs(colour.redComponent * colour.alphaComponent - expected.redComponent * alpha) <= 2 / 255
            && abs(colour.greenComponent * colour.alphaComponent - expected.greenComponent * alpha) <= 2 / 255
            && abs(colour.blueComponent * colour.alphaComponent - expected.blueComponent * alpha) <= 2 / 255
    }

    /// Idle the cell renders no fill; hovered, the grey square (`rowHover`) and the pointing hand; held down, the pressed
    /// fill; the pointer leaving takes the square and the hand away.
    @Test func cellRendersHoverAndPressedAndShowsTheHand() throws {
        // Arrange
        let (button, window, shapes) = Self.cell()

        // Act
        let idle = try Self.renderedFill(of: button)
        button.pointerHoverChanged(true)
        let hovered = try Self.renderedFill(of: button)
        button.isHighlighted = true
        let pressed = try Self.renderedFill(of: button)
        button.isHighlighted = false
        button.pointerHoverChanged(false)
        let left = try Self.renderedFill(of: button)
        window.close()

        // Assert
        #expect(idle == nil)
        #expect(Self.matches(hovered, .rowHover, in: button))
        #expect(Self.matches(pressed, button.pressedFill, in: button))
        #expect(left == nil)
        #expect(shapes.shown == [.pointingHand, .arrow])
    }

    /// Available formatting buttons keep 3:1 contrast against the measured bars with the editor unfocused.
    @Test func unfocusedFormattingStillReadsAsAvailable() {
        // Arrange
        let samples: [(DesignAppearance, UInt32)] = [
            (.light, 0xF8F8F8), (.dark, 0x25282D), (.highContrastLight, 0xF8F8F8), (.highContrastDark, 0x25282D),
        ]
        let row = ComposerFormattingRow(target: nil, action: #selector(NSResponder.selectAll(_:)))

        // Act
        row.show(active: [], focused: false)
        let ratios = samples.map { appearance, background in
            FabricColor.resolved(.composerFormatQuietGlyph, in: appearance).contrast(with: SRGBValue(hex: background))
        }

        // Assert
        #expect(row.cells.allSatisfy { $0.isEnabled && $0.tint == .composerFormatQuietGlyph })
        #expect(ratios.allSatisfy { $0 >= 3 }, "\(ratios)")
    }

    /// A disabled cell (Commands once the box holds text) shows no hover square and no pressed fill.
    @Test func disabledCellShowsNoHoverOrPress() throws {
        // Arrange
        let (button, window, _) = Self.cell()
        button.isEnabled = false

        // Act
        button.pointerHoverChanged(true)
        let hovered = try Self.renderedFill(of: button)
        button.isHighlighted = true
        let pressed = try Self.renderedFill(of: button)
        window.close()

        // Assert
        #expect(hovered == nil)
        #expect(pressed == nil)
    }

    /// An attachment chip's ✕ is drawn and takes the keyboard, so Tab reaches it; it is invisible and takes no click
    /// until the chip is hovered or the ✕ has the keyboard, and shows while it has it. (The window's content view lies at
    /// the window's origin unflipped, so a window point is a point of its own superview, which its `hitTest` takes.)
    @Test func chipRemoveIsReachableByKeyboardAndShowsWithFocus() throws {
        // Arrange
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let url = URL(fileURLWithPath: "/notes.txt")
        let chip = ComposerChipView(content: ComposerChipContent(attachment: .file(url), size: { _ in 17 }), attachment: .file(url), image: nil)
        chip.frame = CGRect(origin: CGPoint(x: 40, y: 40), size: chip.content.size)
        window.contentView?.addSubview(chip)
        chip.layoutSubtreeIfNeeded()
        let content = try #require(window.contentView)
        let centre = chip.remove.convert(CGPoint(x: chip.remove.bounds.midX, y: chip.remove.bounds.midY), to: nil)

        // Act
        let before = (alpha: chip.remove.alphaValue, hit: content.hitTest(centre) === chip.remove)
        let took = window.makeFirstResponder(chip.remove)
        let focused = (alpha: chip.remove.alphaValue, hit: content.hitTest(centre) === chip.remove)
        window.makeFirstResponder(nil)
        let after = chip.remove.alphaValue
        window.close()

        // Assert
        #expect(!chip.remove.isHidden)
        #expect(chip.remove.acceptsFirstResponder)
        #expect(before.alpha == 0 && !before.hit)
        #expect(took)
        #expect(focused.alpha == 1 && focused.hit)
        #expect(after == 0)
    }

    /// The chip keeps its entire 20 pt Remove target when the pointer crosses either 6 pt overhang.
    @Test func chipRemoveKeepsItsHitTargetThroughBothOverhangs() throws {
        // Arrange
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = try #require(window.contentView)
        let attachment = ComposerAttachment.file(URL(fileURLWithPath: "/notes.txt"))
        let chip = ComposerChipView(content: ComposerChipContent(attachment: attachment, size: { _ in 17 }), attachment: attachment, image: nil)
        chip.frame = CGRect(origin: CGPoint(x: 40, y: 40), size: chip.content.size)
        content.addSubview(chip)
        chip.layoutSubtreeIfNeeded()
        let inside = chip.convert(NSPoint(x: chip.bounds.midX, y: chip.bounds.midY), to: nil)
        let top = chip.convert(NSPoint(x: chip.remove.frame.midX, y: -3), to: nil)
        let end = chip.convert(NSPoint(x: chip.bounds.maxX + 3, y: chip.remove.frame.midY), to: nil)
        let corner = chip.convert(NSPoint(x: chip.bounds.maxX + 3, y: -3), to: nil)
        let enter = try Self.hoverEvent(.mouseEntered, at: inside)
        let topMove = try Self.hoverEvent(.mouseMoved, at: top)
        let endMove = try Self.hoverEvent(.mouseMoved, at: end)
        let cornerMove = try Self.hoverEvent(.mouseMoved, at: corner)
        let exit = try Self.hoverEvent(.mouseExited, at: .zero)

        // Act
        let hidden = content.hitTest(top) === chip.remove
        chip.mouseEntered(with: enter)
        chip.mouseMoved(with: topMove)
        let atTop = chip.remove.alphaValue == 1 && content.hitTest(top) === chip.remove
        chip.mouseMoved(with: endMove)
        let atEnd = chip.remove.alphaValue == 1 && content.hitTest(end) === chip.remove
        chip.mouseMoved(with: cornerMove)
        let atCorner = chip.remove.alphaValue == 1 && content.hitTest(corner) === chip.remove
        chip.mouseExited(with: exit)
        let left = chip.remove.alphaValue
        window.close()

        // Assert
        #expect(!hidden)
        #expect(chip.remove.frame.size == CGSize(width: 20, height: 20))
        #expect(atTop && atEnd && atCorner)
        #expect(left == 0)
    }

    /// Supplies pointer locations without moving the mouse or ordering the test window.
    private static func hoverEvent(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
        if type == .mouseMoved {
            return try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        }
        return try #require(NSEvent.enterExitEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, trackingNumber: 0, userData: nil))
    }

}

/// The pointer shapes a view showed, in order.
@MainActor
final class ComposerShapeRecord {
    /// The shapes.
    var shown: [PointerShape] = []
}
