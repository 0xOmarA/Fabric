import AppKit
import FabricCore
import FabricPresentation
import Testing

@testable import FabricUI

/// The setup pages' controls answer the pointer (DESIGN 3.22.2, "Hover, press and pointer"). AppKit's hover tracking
/// cannot be driven by a posted event, so each test puts a control in its hovered and pressed states through the entry
/// points the tracking calls (`PointerHover` calls `pointerHoverChanged`; a click's tracking highlights the button's
/// cell, as `highlight(_:)` does), renders it, and reads the ink. The pointer shapes are read from each control's
/// `PointerCursor`, which never sets the real cursor here. No window is shown.
@MainActor
@Suite(.serialized)
struct SetupPointerTests {
    /// The quiet button (Skip for Now, Back, Cancel, Later, Not Now) shows `rowHover` round its words while hovered and
    /// `rowHover` twice over while pressed, on a plate that reaches past the button and lies under its title; at rest
    /// nothing. The pointing hand shows while hovered and the arrow comes back when it leaves.
    @Test func quietButtonShowsThePlateWhileHoveredAndDarkerWhilePressed() throws {
        // Arrange
        let button = SetupQuietButton(title: "Skip for Now", font: SetupText.stepSkipFont)
        var shapes: [PointerShape] = []
        button.pointerCursor.show = { shapes.append($0) }
        let page = WhitePage(frame: NSRect(x: 0, y: 0, width: 300, height: 80))
        let window = SetupFlowHarness.window(showing: page)
        window.appearance = NSAppearance(named: .aqua)
        button.setFrameOrigin(NSPoint(x: 60, y: 20))
        page.addSubview(button)
        let probe = NSPoint(x: button.frame.minX - SetupQuietButton.plate.x / 2, y: button.frame.midY)

        // Act
        let rest = try Self.colour(of: page, at: probe)
        button.pointerHoverChanged(true)
        let hovered = try Self.colour(of: page, at: probe)
        button.highlight(true)
        let pressed = try Self.colour(of: page, at: probe)
        button.highlight(false)
        button.pointerHoverChanged(false)
        let after = try Self.colour(of: page, at: probe)
        let below = page.subviews.firstIndex { $0 === button.plateView }.map { $0 < (page.subviews.firstIndex { $0 === button } ?? 0) }
        window.close()

        // Assert
        let hover = FabricColor.resolved(.rowHover, in: DesignAppearance(NSAppearance(named: .aqua)!, contrast: .standard))
        let twice = hover.withAlpha(1 - (1 - hover.alpha) * (1 - hover.alpha))
        #expect(rest == 0xFFFFFF, "\(String(rest, radix: 16))")
        #expect(SetupPagesTests.near(hovered, Self.hex(hover.over(Self.paper))), "\(String(hovered, radix: 16))")
        #expect(SetupPagesTests.near(pressed, Self.hex(twice.over(Self.paper))), "\(String(pressed, radix: 16))")
        #expect(pressed < hovered && hovered < rest)
        #expect(after == 0xFFFFFF, "\(String(after, radix: 16))")
        #expect(below == true, "the plate lies under the button")
        #expect(shapes == [.pointingHand, .arrow], "\(shapes)")
    }

    /// A setup button's press begun by the cell's setter, as a real click's press begins (`NSButton.highlight(_:)`), and
    /// ended past it, as AppKit's click tracking ends it (`highlight(_:withFrame:in:)`): the button is no longer pressed
    /// (the rail's tiles, which share the cell, kept their press after every click: row K13, 2026-11-17).
    @Test func aPressAppKitEndsPastTheSetterLeavesTheButtonUnpressed() {
        // Arrange
        let quiet = SetupQuietButton(title: "Skip for Now", font: SetupText.stepSkipFont)
        let primary = SetupPrimaryButton(title: "Continue", contrast: .standard)

        // Act
        quiet.highlight(true)
        primary.highlight(true)
        let pressed = (quiet.isPressed, primary.isPressed)
        quiet.cell?.highlight(false, withFrame: quiet.bounds, in: quiet)
        primary.cell?.highlight(false, withFrame: primary.bounds, in: primary)

        // Assert
        #expect(pressed == (true, true))
        #expect(!quiet.isPressed)
        #expect(!primary.isPressed)
    }

    /// The aubergine primary (Continue, Sign In, Done) darkens while hovered and darkens again while pressed, by the
    /// black DESIGN gives; a busy or disabled primary does neither. The prominent method button follows the primary.
    @Test func primaryDarkensWhileHoveredAndAgainWhilePressed() throws {
        // Arrange
        let primary = SetupPrimaryButton(title: "Continue", contrast: .standard)
        let busy = SetupPrimaryButton(title: "Sign In", contrast: .standard)
        busy.activity = .running
        let prominent = SetupMethodButton(method: SetupMethod("Continue in Browser", style: .prominent, action: .submitServer), contrast: .standard)
        let aubergine = FabricColor.resolved(.signInPrimary, in: DesignAppearance(NSAppearance(named: .aqua)!, contrast: .standard))

        // Act
        let rest = try SetupPagesTests.pixels(of: primary).fill
        primary.pointerHoverChanged(true)
        let hovered = try SetupPagesTests.pixels(of: primary).fill
        primary.highlight(true)
        let pressed = try SetupPagesTests.pixels(of: primary).fill
        busy.pointerHoverChanged(true)
        busy.highlight(true)
        let busyFill = try SetupPagesTests.pixels(of: busy).fill
        prominent.pointerHoverChanged(true)
        let prominentHovered = try SetupPagesTests.pixels(of: prominent).fill

        // Assert
        #expect(SetupPagesTests.near(rest, Self.hex(aubergine)), "\(String(rest, radix: 16))")
        #expect(SetupPagesTests.near(hovered, Self.hex(SRGBValue.black(alpha: SetupPrimaryButton.shade.hovered).over(aubergine))), "\(String(hovered, radix: 16))")
        #expect(SetupPagesTests.near(pressed, Self.hex(SRGBValue.black(alpha: SetupPrimaryButton.shade.pressed).over(aubergine))), "\(String(pressed, radix: 16))")
        #expect(pressed != hovered && hovered != rest)
        #expect(SetupPagesTests.near(busyFill, Self.hex(aubergine)), "\(String(busyFill, radix: 16))")
        #expect(SetupPagesTests.near(prominentHovered, hovered), "\(String(prominentHovered, radix: 16))")
    }

    /// A setup link (Forgot password?, Create Account…, Try Again, Resend Code, Use Anyway…) is the shared link button:
    /// underlined while hovered, drawn with more ink then, and acting on the first click while Fabric's window is not
    /// the active one; a disabled link (Create Account… while the page checks the server) stays plain.
    @Test func setupLinksUnderlineWhileHoveredAndTakeTheFirstClick() throws {
        // Arrange
        var retrying = SetupPagesTests.named
        retrying.retry = .signInWithPassword
        let view = SetupPageView(
            page: SetupPages.page(for: .choosing(SetupPagesTests.everyMethod(), .connection(.offline)), context: retrying), appIcon: nil,
            options: .fixed(.standard))
        let window = SetupFlowHarness.window(showing: view)
        window.appearance = NSAppearance(named: .aqua)
        let links = Self.descendants(of: view).compactMap { $0 as? ContentLinkButton }
        let forgot = try #require(links.first { $0.title == SetupCopy.forgotPassword })
        let tryAgain = try #require(links.first { $0.title == SetupCopy.tryAgain })
        for link in links {
            link.pointerHand.cursor.show = { _ in }
        }
        let disabled = ContentLinkButton(title: SetupCopy.createAccount, ink: .fixed(.metaText))
        disabled.isEnabled = false

        // Act
        let rest = try Self.inkedPixels(of: forgot)
        forgot.pointerHoverChanged(true)
        tryAgain.pointerHoverChanged(true)
        let hovered = try Self.inkedPixels(of: forgot)
        disabled.pointerHoverChanged(true)
        window.close()

        // Assert
        #expect(forgot.isUnderlined && tryAgain.isUnderlined)
        #expect(hovered > rest, "pixels with ink: \(rest) at rest, \(hovered) hovered")
        #expect(links.allSatisfy { $0.acceptsFirstMouse(for: nil) })
        #expect(!disabled.isUnderlined)
    }

    /// Every button a setup page draws answers the pointer: its links are the shared link button and its other buttons
    /// setup pointer buttons.
    @Test func everyButtonOfAPageAnswersThePointer() {
        // Arrange
        var retrying = SetupPagesTests.named
        retrying.retry = .signInWithPassword
        let page = SetupPages.page(for: .choosing(SetupPagesTests.everyMethod(), .connection(.offline)), context: retrying)

        // Act
        let view = SetupPageView(page: page, appIcon: nil, options: .fixed(.standard))
        let window = SetupFlowHarness.window(showing: view)
        let buttons = Self.descendants(of: view).compactMap { $0 as? NSButton }
        let plain = buttons.filter { !($0 is SetupPointerButton) && !($0 is ContentLinkButton) }.map(\.title)
        let links = buttons.compactMap { $0 as? ContentLinkButton }.map(\.title)
        window.close()

        // Assert
        #expect(plain.isEmpty, "buttons that do not answer the pointer: \(plain)")
        #expect(links.contains(SetupCopy.tryAgain) && links.contains(SetupCopy.forgotPassword), "\(links)")
    }

    /// The method buttons and the checkbox show the pointing hand while hovered, as everything a click acts on does;
    /// an outlined method button shows `rowHover` while hovered and keeps it while pressed (DESIGN 3.22.2).
    @Test func methodButtonsAndTheCheckboxShowTheHand() throws {
        // Arrange
        let method = SetupMethodButton(method: SetupMethod("Continue with example.org", action: .submitServer), contrast: .standard)
        let checkbox = SetupCheckboxButton(title: "I agree to the", isOn: false, contrast: .standard)
        var shapes: [PointerShape] = []
        method.pointerCursor.show = { shapes.append($0) }
        checkbox.pointerCursor.show = { shapes.append($0) }
        let card = FabricColor.resolved(.cardBackground, in: DesignAppearance(NSAppearance(named: .aqua)!, contrast: .standard))

        // Act
        let rest = try SetupPagesTests.pixels(of: method).fill
        method.pointerHoverChanged(true)
        let hovered = try SetupPagesTests.pixels(of: method).fill
        checkbox.pointerHoverChanged(true)
        method.pointerHoverChanged(false)
        method.highlight(true)
        let pressed = try SetupPagesTests.pixels(of: method).fill

        // Assert
        #expect(shapes == [.pointingHand, .pointingHand, .arrow], "\(shapes)")
        #expect(rest == Self.hex(card), "\(String(rest, radix: 16))")
        #expect(pressed == hovered && pressed != rest, "rest \(String(rest, radix: 16)), hovered \(String(hovered, radix: 16)), pressed \(String(pressed, radix: 16))")
    }

    /// A click in a field's box around its line puts the focus in the field, as the text cursor there says it will.
    @Test func aClickInTheFieldBoxFocusesItsField() throws {
        // Arrange
        let field = NSTextField(string: "")
        let box = SetupFieldBox(field: field)
        let page = WhitePage(frame: NSRect(x: 0, y: 0, width: 440, height: 80))
        let window = SetupFlowHarness.window(showing: page)
        box.frame = NSRect(x: 10, y: 10, width: 420, height: SetupFieldBox.height + 2 * SetupFieldBox.outset)
        page.addSubview(box)
        page.layoutSubtreeIfNeeded()
        let corner = box.convert(NSPoint(x: box.boxRect.minX + 4, y: box.boxRect.minY + 4), to: nil)
        let click = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseDown, location: corner, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))

        // Act
        let before = field.currentEditor()
        box.mouseDown(with: click)
        let after = field.currentEditor()
        window.close()

        // Assert
        #expect(before == nil)
        #expect(after != nil, "the field is being edited")
    }

    // MARK: Helpers

    /// The white the test page draws.
    static let paper = SRGBValue(red: 1, green: 1, blue: 1)

    /// The colour of `view` drawn at `point` (view coordinates), as `0xRRGGBB` in sRGB.
    static func colour(of view: NSView, at point: NSPoint) throws -> Int {
        let cached = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: cached)
        let bitmap = try #require(cached.converting(to: .sRGB, renderingIntent: .default))
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        let y = view.isFlipped ? point.y : view.bounds.height - point.y
        let colour = try #require(bitmap.colorAt(x: Int(point.x * scale), y: Int(y * scale)))
        return [colour.redComponent, colour.greenComponent, colour.blueComponent].reduce(0) { ($0 << 8) | Int(($1 * 255).rounded()) }
    }

    /// How many pixels of `view`'s drawing hold ink.
    static func inkedPixels(of view: NSView) throws -> Int {
        let cached = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: cached)
        let bitmap = try #require(cached.converting(to: .sRGB, renderingIntent: .default))
        return (0..<bitmap.pixelsHigh).reduce(0) { count, y in
            count + (0..<bitmap.pixelsWide).filter { x in (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 }.count
        }
    }

    /// Every view under `view`.
    static func descendants(of view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }

    /// `colour` as `0xRRGGBB`.
    static func hex(_ colour: SRGBValue) -> Int {
        [colour.red, colour.green, colour.blue].reduce(0) { ($0 << 8) | Int(($1 * 255).rounded()) }
    }
}

/// A page that draws white, as a setup page's `cardBackground` does in light, so a plate's ink can be read over it.
private final class WhitePage: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
    }
}
