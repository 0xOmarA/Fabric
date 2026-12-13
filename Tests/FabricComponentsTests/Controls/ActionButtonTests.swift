import AppKit
import FabricComponents
import Foundation
import Testing

/// Knows the C67 geometry, the visible state ordering and the native action rules.
@MainActor
struct ActionButtonTests {
    /// Which C67 size and label the button uses.
    enum Placement: CaseIterable, Equatable, Sendable {
        /// A 28 pt text action with Return.
        case primary
        /// A 28 pt destructive action which never takes Return automatically.
        case destructive
        /// A 22 pt action in an inline feedback line.
        case inline
        /// A 20 pt quiet close or more action.
        case icon

        /// The measured face expected from production.
        @MainActor
        var metrics: ContentButtonMetrics {
            switch self {
            case .primary, .destructive: ContentButtonMetrics(height: 28, radius: 6, padding: 12, outlineWidth: 0)
            case .inline: ContentButtonMetrics(height: 22, radius: 5, padding: 8, outlineWidth: 1)
            case .icon: ContentButtonMetrics(height: 20, radius: 6, padding: 0, outlineWidth: 0)
            }
        }

        /// The pending action's native Return policy.
        var purpose: ContentButtonPurpose {
            switch self {
            case .primary: .defaultAction
            case .destructive: .destructive
            case .inline, .icon: .ordinary
            }
        }
    }

    /// Raw colour assertions catch the hover and press precedence and a disabled face retaining either one.
    @Test(arguments: ComponentGalleryAppearance.allCases, Placement.allCases)
    func buttonKeepsItsIntrinsicSizeAndDropsInteractionWhileDisabled(appearance: ComponentGalleryAppearance, placement: Placement) throws {
        // Arrange
        let title = "Continue"
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let glyph = NSImage(size: CGSize(width: 8, height: 8), flipped: false) { rect in
            NSColor.white.setFill()
            rect.fill()
            return true
        }
        let content = placement == .icon ? ContentButtonLabel.icon(glyph, "Close") : .title(title, font)
        let button = ContentButtonView(content, metrics: placement.metrics, purpose: placement.purpose) { _, state, enabled in
            let fill: NSColor?
            if !enabled {
                fill = .black
            } else {
                switch state {
                case .rest: fill = placement == .icon ? nil : .blue
                case .hovered: fill = .magenta
                case .pressed: fill = .red
                }
            }
            return ContentButtonColours(fill: fill, ink: .white)
        }
        let size = button.intrinsicContentSize

        // Act
        let rest = try Self.fill(button, size: size, appearance: appearance)
        let glyphPixel = placement == .icon ? try Self.fill(button, size: size, appearance: appearance, centre: true) : nil
        button.setHovered(true)
        let hover = try Self.fill(button, size: size, appearance: appearance)
        button.isHighlighted = true
        let held = try Self.fill(button, size: size, appearance: appearance)
        let cell = try #require(button.cell)
        cell.isHighlighted = false
        button.updateCell(cell)
        let released = try Self.fill(button, size: size, appearance: appearance)
        cell.isHighlighted = true
        button.updateCell(cell)
        let reentered = try Self.fill(button, size: size, appearance: appearance)
        button.highlight(false)
        button.highlight(true)
        let pressed = try Self.fill(button, size: size, appearance: appearance)
        button.isEnabled = false
        let disabled = try Self.fill(button, size: size, appearance: appearance)
        button.isEnabled = true
        let resumed = try Self.fill(button, size: size, appearance: appearance)

        // Assert
        #expect(size.height == placement.metrics.height)
        #expect(placement == .icon ? size.width == 20 : size.width > size.height)
        #expect(button.keyEquivalent == (placement == .primary ? "\r" : ""))
        #expect(placement == .icon ? button.cell?.accessibilityLabel() == "Close" && button.toolTip == "Close" : button.title == title)
        if placement == .icon {
            #expect(button.image === glyph && glyphPixel == [255, 255, 255, 255])
        }
        #expect(rest == (placement == .icon ? [0, 0, 0, 0] : [0, 0, 255, 255]))
        #expect(hover == [255, 0, 255, 255] && pressed == [255, 0, 0, 255])
        #expect(held == pressed && reentered == pressed && released == hover)
        #expect(disabled == [0, 0, 0, 255] && resumed == rest)
    }

    /// The measured call title shares its fitted width and plate with the ordinary content control.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func callTitleKeepsItsPaddingAndContinuousPlate(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let leading = 16 + CallButtonMetrics.glyphGap
        let width = ContentButtonMetrics.fittedTitleWidth(title: 29.5, leadingItem: leading, padding: CallButtonMetrics.padding)
        let size = CGSize(width: width, height: 30)
        let button = ActionButtonView(frame: CGRect(origin: .zero, size: size))
        let font = NSFont.systemFont(ofSize: 14, weight: .bold)
        let glyph = NSImage(size: CGSize(width: 16, height: 12))

        // Act
        CallButtonFace.show(on: button, title: "Join", glyph: nil, font: font, ink: .white, fill: .blue, radius: 6, pressed: false)
        let titleWidth = CallButtonFace.fittingWidth(of: button)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in button })
        let inside = try #require(bitmap.colorAt(x: 8, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB))
        let corner = try #require(bitmap.colorAt(x: 0, y: 0))
        CallButtonFace.show(on: button, title: "Join", glyph: glyph, font: font, ink: .white, fill: .blue, radius: 6, pressed: true)
        let held = try #require(button.layer?.backgroundColor.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB))
        let glyphWidth = CallButtonFace.fittingWidth(of: button)
        let withGlyph = button.attributedTitle.string
        button.isEnabled = false
        CallButtonFace.show(on: button, title: "Join", glyph: glyph, font: font, ink: .white, fill: .blue, radius: 6, pressed: true)
        let disabled = try #require(button.layer?.backgroundColor.flatMap(NSColor.init(cgColor:))?.usingColorSpace(.sRGB))

        // Assert
        #expect(width == 84 && CallButtonMetrics.titleSize == 14 && CallButtonMetrics.leaveTitleSize == 15)
        #expect(button.layer?.cornerRadius == 6 && button.layer?.cornerCurve == .continuous)
        #expect(inside.blueComponent > 0.95 && inside.alphaComponent == 1 && corner.alphaComponent == 0)
        #expect(glyphWidth - titleWidth == 22 && withGlyph == " Join")
        #expect(abs(held.blueComponent - 0.76) < 0.02 && held.alphaComponent == 1)
        #expect(disabled.blueComponent > 0.95 && button.alphaValue == 0.5)
    }

    /// Local and shared reach do not depend on the position of the button in a sheet. A hidden or disabled button
    /// cannot become a key stop.
    @Test func reachAndKeyboardAdmissionFollowTheInstalledAction() {
        // Arrange
        let button = FirstResponderSample(frame: CGRect(x: 0, y: 0, width: 20, height: 20))
        button.reach = .local
        button.keyboardNavigation = { true }

        // Act
        let local = button.acceptsFirstMouse(for: nil)
        let focused = button.canBecomeKeyView
        button.reach = .shared
        let shared = button.acceptsFirstMouse(for: nil)
        button.keyboardNavigation = { false }
        let withoutNavigation = button.canBecomeKeyView
        button.keyboardNavigation = { true }
        button.isHidden = true
        let hidden = button.canBecomeKeyView
        button.isHidden = false
        button.isEnabled = false

        // Assert
        #expect(local && !shared)
        #expect(focused && !withoutNavigation && !hidden && !button.canBecomeKeyView)
        #expect(!button.acceptsFirstMouse(for: nil))
    }

    /// A pixel well inside the plate and outside the title, in the gallery's RGBA space.
    private static func fill(
        _ button: ContentButtonView, size: CGSize, appearance: ComponentGalleryAppearance, centre: Bool = false
    ) throws -> [UInt8] {
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in button })
        let image = try #require(bitmap.cgImage)
        let data = try #require(image.dataProvider?.data as Data?)
        try #require(image.bitsPerPixel == 32 && image.bitsPerComponent == 8 && image.alphaInfo == .premultipliedLast)
        let offset = image.bytesPerRow * (image.height / 2) + (centre ? image.width / 2 : 8) * 4
        try #require(offset + 4 <= data.count)
        return Array(data[offset..<(offset + 4)])
    }
}

/// Makes key-view admission independent of the physical machine's setting.
private final class FirstResponderSample: ActionButtonView {
    /// Lets the test control only the host's Keyboard Navigation reading.
    override var acceptsFirstResponder: Bool { true }
}
