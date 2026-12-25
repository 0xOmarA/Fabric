import AppKit
import FabricComponents
import FabricStrings
import FabricTestViews
import FabricUI
import Testing

/// The message box's icon buttons (every tool, formatting cell, ⋯ and ✕ is an `IconButton`) show Slack's hover
/// and pressed looks and the pointing hand (`composer/016`, `001`, `003`; the lead's pointer rule), read off the button's
/// rendered layer; and an attachment chip's ✕ stays in the key-view loop, shows while it has the keyboard, and takes no
/// click while invisible (DESIGN.md C56).
@MainActor
struct ComposerButtonStateTests {
    /// A 28 pt cell in a window that is never ordered on screen, its pointer shapes recorded instead of set.
    static func cell() -> (button: IconButton, window: NSWindow, shapes: ComposerShapeRecord) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let button = IconButton(symbol: SymbolUse(.bold, 16), label: "Bold", shape: .composer)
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
        let rep = try ComponentGallery.blankBitmap(size: button.bounds.size)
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

    /// Idle the cell renders no fill; hovered, the grey square (`iconButtonHover`) and the pointing hand; held down, the pressed
    /// fill; the pointer leaving takes the square and the hand away.
    @Test func cellRendersHoverAndPressedAndShowsTheHand() throws {
        let (button, window, shapes) = Self.cell()

        let idle = try Self.renderedFill(of: button)
        button.pointerHoverChanged(true)
        let hovered = try Self.renderedFill(of: button)
        button.isHighlighted = true
        let pressed = try Self.renderedFill(of: button)
        button.isHighlighted = false
        button.pointerHoverChanged(false)
        let left = try Self.renderedFill(of: button)
        window.close()

        #expect(idle == nil)
        #expect(Self.matches(hovered, button.hoverFill, in: button))
        #expect(Self.matches(pressed, button.pressedFill, in: button))
        #expect(left == nil)
        #expect(shapes.shown == [.pointingHand, .arrow])
    }

    /// With the editor unfocused, available formatting buttons stay enabled in the quiet ink: in dark Slack's #B9BABD
    /// dimmed over the dark composer (#45474A), as Slack dims its bar; in light and under Increase Contrast
    /// they keep 3:1 against the bars.
    @Test func unfocusedFormattingStillReadsAsAvailable() {
        let samples: [(DesignAppearance, UInt32)] = [(.light, 0xF8F8F8), (.highContrastLight, 0xF8F8F8), (.highContrastDark, 0x25282D)]
        let row = ComposerFormattingRow(target: nil, action: #selector(NSResponder.selectAll(_:)))

        row.show(active: [], focused: false)
        let ratios = samples.map { appearance, background in
            FabricColor.resolved(.composerFormatQuietGlyph, in: appearance).contrast(with: SRGBValue(hex: background))
        }
        let dark = FabricColor.resolved(.composerFormatQuietGlyph, in: .dark)

        #expect(row.cells.allSatisfy { $0.isEnabled && $0.tint == .composerFormatQuietGlyph })
        #expect(ratios.allSatisfy { $0 >= 3 }, "\(ratios)")
        #expect(dark == SRGBValue(hex: 0x45474A), "\(dark)")
    }

    /// A disabled cell (Commands once the box holds text) shows no hover square and no pressed fill.
    @Test func disabledCellShowsNoHoverOrPress() throws {
        let (button, window, _) = Self.cell()
        button.isEnabled = false

        button.pointerHoverChanged(true)
        let hovered = try Self.renderedFill(of: button)
        button.isHighlighted = true
        let pressed = try Self.renderedFill(of: button)
        window.close()

        #expect(hovered == nil)
        #expect(pressed == nil)
    }

    /// An attachment chip's ✕ is drawn and takes the keyboard, so Tab reaches it; it is invisible and takes no click
    /// until the chip is hovered or the ✕ has the keyboard, and shows while it has it. (The window's content view lies at
    /// the window's origin unflipped, so a window point is a point of its own superview, which its `hitTest` takes.)
    @Test func chipRemoveIsReachableByKeyboardAndShowsWithFocus() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let url = URL(fileURLWithPath: "/notes.txt")
        let chip = ComposerChipView(content: ComposerChipContent(attachment: .file(url), size: { _ in 17 }), attachment: .file(url), image: nil)
        let content = try #require(window.contentView)
        Self.mount(chip, in: content)
        let centre = chip.remove.convert(CGPoint(x: chip.remove.bounds.midX, y: chip.remove.bounds.midY), to: nil)

        let before = (alpha: chip.removeOverlay.alphaValue, hit: content.hitTest(centre) === chip.remove)
        let took = window.makeFirstResponder(chip.remove)
        let focused = (alpha: chip.removeOverlay.alphaValue, hit: content.hitTest(centre) === chip.remove)
        window.makeFirstResponder(nil)
        let after = chip.removeOverlay.alphaValue
        window.close()

        #expect(!chip.remove.isHidden)
        #expect(chip.remove.acceptsFirstResponder)
        #expect(before.alpha == 0 && !before.hit)
        #expect(took)
        #expect(focused.alpha == 1 && focused.hit)
        #expect(after == 0)
    }

    /// The chip reveals Remove while the pointer is on it, and a hidden Remove takes no click.
    @Test func chipRemoveShowsWhileThePointerIsOnTheChip() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = try #require(window.contentView)
        let attachment = ComposerAttachment.file(URL(fileURLWithPath: "/notes.txt"))
        let chip = ComposerChipView(content: ComposerChipContent(attachment: attachment, size: { _ in 17 }), attachment: attachment, image: nil)
        Self.mount(chip, in: content)
        let inside = chip.convert(NSPoint(x: chip.bounds.midX, y: chip.bounds.midY), to: nil)
        let target = chip.remove.convert(NSPoint(x: chip.remove.bounds.midX, y: chip.remove.bounds.midY), to: nil)
        let enter = try Self.hoverEvent(at: inside)
        let exit = try Self.hoverEvent(at: .zero)

        let hidden = content.hitTest(target) === chip.remove
        chip.mouseEntered(with: enter)
        chip.mouseMoved(with: enter)
        let shown = chip.removeOverlay.alphaValue == 1 && content.hitTest(target) === chip.remove
        chip.mouseExited(with: exit)
        let left = chip.removeOverlay.alphaValue == 0 && content.hitTest(target) !== chip.remove
        window.close()

        #expect(!hidden)
        #expect(shown)
        #expect(left)
    }

    /// After a mouse removal the next action should already work under the stationary pointer.
    @Test func removingAFileKeepsTheNextTargetUnderTheMouse() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 400), styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = try #require(window.contentView)
        let fixture = ComposerControllerFixture()
        let surface = ComposerSurfaceTests.surface(fixture)
        content.addSubview(surface)
        fixture.controller.attach(["a", "b", "c"].map { .file(URL(fileURLWithPath: "/\($0).txt")) })
        ComposerSurfaceTests.lay(surface)
        let first = try #require(surface.chips.first)
        let second = surface.chips[1]
        let point = first.remove.convert(CGPoint(x: 14, y: 6), to: nil)
        let number = window.windowNumber
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0, windowNumber: number,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 0))
        surface.focusEvent = { click }
        first.mouseEntered(with: try Self.hoverEvent(at: first.convert(CGPoint(x: 20, y: 30), to: nil)))
        first.removeOverlay.mouseEntered(with: try Self.hoverEvent(at: point))
        let active = content.hitTest(point) === first.remove

        first.remove.performClick(nil)
        ComposerSurfaceTests.lay(surface)
        let next = content.hitTest(point) === second.remove
        second.removeOverlay.mouseExited(with: try Self.hoverEvent(at: .zero))
        let hidden = second.removeOverlay.alphaValue == 0
        surface.focusEvent = { nil }
        second.remove.performClick(nil)
        ComposerSurfaceTests.lay(surface)

        #expect(active)
        #expect(next)
        #expect(hidden)
        #expect(surface.chips.map(\.content.name) == ["c.txt"])
        #expect(surface.chips.first?.removeOverlay.alphaValue == 0)
    }

    @Test func aFocusedFileStaysInViewOrIsRevealedBeforeRemoval() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 480), styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let fixture = ComposerControllerFixture()
        fixture.controller.window = window
        let surface = ComposerSurfaceTests.surface(fixture)
        window.contentView?.addSubview(surface)
        fixture.controller.attach(["a", "b", "c", "d"].map { .file(URL(fileURLWithPath: "/\($0).txt")) })
        ComposerSurfaceTests.lay(surface)
        let last = try #require(surface.chips.last)
        let band = try #require(last.enclosingScrollView as? ComposerAttachmentBand)
        try #require(window.makeFirstResponder(last.remove))

        surface.frame.size.width = 420
        ComposerSurfaceTests.lay(surface)
        #expect(band.documentVisibleRect.contains(last.frame))

        band.contentView.scroll(to: .zero)
        try #require(!band.documentVisibleRect.intersects(last.frame))
        last.remove.performClick(nil)
        #expect(surface.chips.count == 4 && band.documentVisibleRect.contains(last.frame))
        last.remove.performClick(nil)
        #expect(surface.chips.map(\.content.name) == ["a.txt", "b.txt", "c.txt"])
        #expect(window.firstResponder === fixture.controller.textView)
    }

    /// The overhang is a sibling and can get its entry before or after the chip's
    /// exit. Neither order may hide the button on the way to its outer half.
    @Test(arguments: ["proof.png", "Gallery one review copy.pdf"])
    func crossingIntoRemoveKeepsItClickable(name: String) throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 200), styleMask: .titled, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let content = try #require(window.contentView)
        let chip = ComposerChipsAndPillTests.chip("/desk/" + name)
        Self.mount(chip, in: content)
        let inside = chip.convert(CGPoint(x: 20, y: 30), to: nil)
        let outside = chip.remove.convert(CGPoint(x: 14, y: 6), to: nil)

        let toChip = try Self.hoverEvent(at: inside)
        let toButton = try Self.hoverEvent(at: outside)

        #expect(!chip.bounds.contains(chip.convert(outside, from: nil)))
        #expect(content.hitTest(outside) !== chip.remove)
        #expect(chip.drawnTooltip(at: inside)?.1.title == name)
        #expect(chip.drawnTooltip(at: inside)?.1.subtitle == chip.content.byteCount)
        for exitFirst in [true, false] {
            chip.mouseEntered(with: toChip)
            if exitFirst { chip.mouseExited(with: toButton) }
            chip.removeOverlay.mouseEntered(with: toButton)
            if !exitFirst { chip.mouseExited(with: toButton) }
            chip.mouseMoved(with: toButton)
            #expect(content.hitTest(outside) === chip.remove)
            chip.removeOverlay.mouseExited(with: toChip)
            #expect(chip.removeOverlay.alphaValue == 1)
            chip.mouseExited(with: try Self.hoverEvent(at: .zero))
            #expect(chip.removeOverlay.alphaValue == 0 && content.hitTest(outside) !== chip.remove)
        }
    }

    /// VoiceOver reads Remove inside its chip, though the view overhangs the chip from the band, and only there.
    @Test func chipRemoveIsReadAsPartOfTheChip() throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = try #require(window.contentView)
        let attachment = ComposerAttachment.file(URL(fileURLWithPath: "/notes.txt"))
        let chip = ComposerChipView(content: ComposerChipContent(attachment: attachment, size: { _ in 17 }), attachment: attachment, image: nil)
        Self.mount(chip, in: content)

        let children = chip.accessibilityChildren() ?? []
        let overlayChildren = chip.removeOverlay.accessibilityChildren() ?? []
        let action = try #require(chip.remove.cell)
        window.close()

        #expect(children.filter { ($0 as AnyObject) === action }.count == 1)
        #expect(action.accessibilityRole() == .button)
        #expect(overlayChildren.isEmpty)
        #expect((action.accessibilityParent() as AnyObject?) === chip)
    }

    /// Mounts `chip` as the composer's chip band does, with its Remove over it.
    private static func mount(_ chip: ComposerChipView, in content: NSView) {
        let document = ComposerAttachmentBand.ChipDocument(frame: content.bounds)
        content.addSubview(document)
        chip.frame = CGRect(origin: CGPoint(x: 40, y: 40), size: chip.content.size)
        document.addSubview(chip)
        chip.layoutSubtreeIfNeeded()
    }

    /// Supplies pointer locations without moving the mouse or ordering the test window.
    private static func hoverEvent(at point: NSPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
    }

}

/// The pointer shapes a view showed, in order.
@MainActor
final class ComposerShapeRecord {
    var shown: [PointerShape] = []
}
