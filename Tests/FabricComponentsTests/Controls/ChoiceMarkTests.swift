import AppKit
import FabricComponents
import Foundation
import Testing

/// The production choice mark rendered at 2× offscreen.
@MainActor
struct ChoiceMarkTests {
    /// The measured checkbox and radio sizes.
    nonisolated static let variants: [ChoiceMarkVariant] = [.preferences(.checkbox), .preferences(.radio), .details, .setup]

    /// A missing check, swapped colour, wrong size or square radio changes a measured pixel.
    @Test(arguments: ChoiceMarkTests.variants, ComponentGalleryAppearance.allCases)
    func choiceMarkRendersBothValues(variant: ChoiceMarkVariant, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let palette = appearance.choicePalette
        let button = ChoiceMarkView(variant: variant, isOn: false, label: "Allow replies", palette: palette)
        let size = button.frame.size
        let measuredSide = variant == .details ? 14 : 13

        // Act
        let offImage = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in button })
        let off = try MarkPixels(offImage)
        button.show(isOn: true, label: "Allow replies", palette: palette)
        let onImage = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in button })
        let on = try MarkPixels(onImage)
        if variant == .setup {
            try SetupGalleryPNG.write(offImage, name: "choice-off-\(appearance)")
            try SetupGalleryPNG.write(onImage, name: "choice-on-\(appearance)")
        }
        let midpoint = measuredSide
        let checkY = variant == .details ? 19 : 18
        let checkX = variant == .details ? 12 : 11
        let cornerAlpha = on.colour(x: 3, y: 3).alphaComponent

        // Assert
        #expect(button.focusRingMaskBounds.size == CGSize(width: measuredSide, height: measuredSide))
        #expect(off.width == measuredSide * 2 && off.height == measuredSide * 2)
        #expect(Self.matches(off.colour(x: midpoint, y: midpoint), palette.off))
        if variant == .preferences(.radio) {
            #expect(Self.matches(on.colour(x: midpoint, y: midpoint), palette.on))
            #expect(cornerAlpha < 0.1)
        } else {
            #expect(Self.matches(on.colour(x: midpoint, y: 4), palette.on))
            #expect(Self.matches(on.colour(x: checkX, y: checkY), palette.ink))
            #expect(cornerAlpha > 0.75)
        }
    }

    /// A checked Preferences mark keeps its check and exact bounds during the native hold.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func preferencesCheckboxShadesItsCommittedValueWhileHeld(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let palette = appearance.choicePalette
        let target = ChoicePresses()
        let button = ChoiceMarkView(variant: .preferences(.checkbox), isOn: true, label: "Correct spelling automatically", palette: palette)
        button.target = target
        button.action = #selector(ChoicePresses.pressed(_:))
        let cell = try #require(button.cell)
        let checked = try MarkPixels(#require(ComponentGallery.bitmap(size: button.bounds.size, appearance: appearance) { _ in button }))

        // Act
        cell.highlight(true, withFrame: button.bounds, in: button)
        let held = try MarkPixels(#require(ComponentGallery.bitmap(size: button.bounds.size, appearance: appearance) { _ in button }))
        let heldValue = button.accessibilityValue() as? Int
        let sentWhileHeld = !target.values.isEmpty
        cell.highlight(false, withFrame: button.bounds, in: button)
        let cancelled = try MarkPixels(#require(ComponentGallery.bitmap(size: button.bounds.size, appearance: appearance) { _ in button }))
        button.performClick(nil)
        let released = try MarkPixels(#require(ComponentGallery.bitmap(size: button.bounds.size, appearance: appearance) { _ in button }))

        // Assert
        let shadedFill = try #require(palette.on.blended(withFraction: 0.1, of: .black))
        #expect(Self.matches(held.colour(x: 13, y: 4), shadedFill))
        #expect(!Self.matches(held.colour(x: 13, y: 4), checked.colour(x: 13, y: 4)))
        #expect(Self.matches(held.colour(x: 11, y: 18), palette.ink))
        #expect(held.colour(x: 3, y: 3).alphaComponent == checked.colour(x: 3, y: 3).alphaComponent)
        #expect(Self.matches(cancelled.colour(x: 13, y: 4), palette.on))
        #expect(Self.matches(released.colour(x: 13, y: 13), palette.off))
        #expect(heldValue == 1 && !sentWhileHeld && target.values == [false])
        #expect(held.width == 26 && held.height == 26 && button.focusRingMaskBounds == button.bounds)
    }

    /// Reuse changes the name and current value. Disabled presses and inactive first clicks cannot dispatch an action.
    @Test(arguments: ChoiceMarkTests.variants)
    func choiceMarkUpdatesInPlace(variant: ChoiceMarkVariant) {
        // Arrange
        let target = ChoicePresses()
        let palette = ComponentGalleryAppearance.light.choicePalette
        let button = ChoiceMarkView(variant: variant, isOn: false, label: "Allow replies", palette: palette)
        button.target = target
        button.action = #selector(ChoicePresses.pressed(_:))

        // Act
        button.performClick(nil)
        let activatedValue = button.accessibilityValue() as? Int
        button.show(isOn: false, label: "Allow invitations", palette: ComponentGalleryAppearance.increasedDark.choicePalette)
        button.isEnabled = false
        button.performClick(nil)
        let disabledValue = button.accessibilityValue() as? Int
        let role: NSAccessibility.Role = variant == .preferences(.radio) ? .radioButton : .checkBox

        // Assert
        #expect(target.values == [true])
        #expect(activatedValue == 1 && disabledValue == 0)
        #expect(button.cell?.accessibilityLabel() == "Allow invitations")
        #expect(button.cell?.accessibilityRole() == role)
        #expect(!button.acceptsFirstMouse(for: nil))
        #expect(!button.isEnabled)
    }

    /// The Details heading and sentence keep their measured alignment with the 14 pt checkbox.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func detailsLabelsKeepTheirOffsetFromTheCheckbox(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let mark = ChoiceMarkView(variant: .details, isOn: true, label: "Allow replies", palette: appearance.choicePalette)
        let size = CGSize(width: 150, height: 22)
        let container = NSView(frame: CGRect(origin: .zero, size: size))
        let label = NSTextField(labelWithString: "Allow replies")

        // Act
        let leading = DetailsChoiceMetrics.headingTextInset
        mark.frame.origin = CGPoint(x: leading, y: 4)
        label.frame = CGRect(x: leading + DetailsChoiceMetrics.sentenceIndent, y: 0, width: 110, height: size.height)
        container.addSubview(mark)
        container.addSubview(label)
        let gallery = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in container })

        // Assert
        #expect(mark.frame.minX == 2 && mark.frame.width == 14)
        #expect(label.frame.minX == 27 && gallery.pixelsWide == 300)
    }

    /// Holding the Details choice changes its 14 pt fill. Dragging off restores the same value and exact pixels.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func heldDetailsChoiceShowsAVisibleStepUntilCancelled(appearance: ComponentGalleryAppearance, checked: Bool) throws {
        // Arrange
        let palette = ChoiceMarkPalette(on: .blue, off: .cyan, edge: .black, ink: .white) { _ in
            NSColor.red.withAlphaComponent(0.35)
        }
        let choice = ChoiceMarkView(variant: .details, isOn: checked, label: "Allow replies", palette: palette)
        let cell = try #require(choice.cell)
        let size = choice.bounds.size

        // Act
        let rest = try MarkPixels(#require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in choice }))
        cell.highlight(true, withFrame: choice.bounds, in: choice)
        let held = try MarkPixels(#require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in choice }))
        cell.highlight(false, withFrame: choice.bounds, in: choice)
        let cancelled = try MarkPixels(#require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in choice }))

        // Assert
        #expect(size == CGSize(width: 14, height: 14) && choice.isChecked == checked)
        #expect(held.colour(x: 14, y: 5).redComponent > rest.colour(x: 14, y: 5).redComponent + 0.2)
        #expect(Self.matches(cancelled.colour(x: 14, y: 5), rest.colour(x: 14, y: 5)))
    }

    /// Allows for pixel quantization and colour-space conversion.
    private static func matches(_ pixel: NSColor, _ expected: NSColor) -> Bool {
        guard let expected = expected.usingColorSpace(.sRGB) else {
            return false
        }
        return abs(pixel.redComponent - expected.redComponent) < 0.05
            && abs(pixel.greenComponent - expected.greenComponent) < 0.05
            && abs(pixel.blueComponent - expected.blueComponent) < 0.05
    }
}

/// A copy of the render in sRGB RGBA with a known byte order.
private struct MarkPixels {
    /// Pixel columns.
    let width: Int
    /// Pixel rows, starting at the top.
    let height: Int
    /// The distance in bytes between consecutive rows.
    private let stride: Int
    /// The premultiplied channels, red first and alpha last.
    private let bytes: Data

    /// Reads RGBA from the bitmap produced by the offscreen gallery.
    init(_ bitmap: NSBitmapImageRep) throws {
        let image = try #require(bitmap.cgImage)
        try #require(image.bitsPerPixel == 32 && image.bitsPerComponent == 8 && image.alphaInfo == .premultipliedLast)
        width = image.width
        height = image.height
        stride = image.bytesPerRow
        bytes = try #require(image.dataProvider?.data as Data?)
        try #require(bytes.count >= stride * height)
    }

    /// A pixel at column x and top-down row y.
    func colour(x: Int, y: Int) -> NSColor {
        guard x >= 0, y >= 0, x < width, y < height else {
            return NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)
        }
        let index = y * stride + x * 4
        let alpha = CGFloat(bytes[index + 3])
        guard alpha > 0 else {
            return NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0)
        }
        return NSColor(
            srgbRed: CGFloat(bytes[index]) / alpha, green: CGFloat(bytes[index + 1]) / alpha,
            blue: CGFloat(bytes[index + 2]) / alpha, alpha: alpha / 255)
    }
}

/// Distinct fixture roles for each appearance. The UI test checks which colours Fabric supplies.
private extension ComponentGalleryAppearance {
    /// Distinct fills and strokes make a misrouted colour easy to see.
    @MainActor var choicePalette: ChoiceMarkPalette {
        switch self {
        case .light: ChoiceMarkPalette(on: .blue, off: .white, edge: .gray, ink: .black)
        case .dark: ChoiceMarkPalette(on: .cyan, off: .black, edge: .white, ink: .gray)
        case .increasedLight: ChoiceMarkPalette(on: .green, off: .white, edge: .black, ink: .white)
        case .increasedDark: ChoiceMarkPalette(on: .magenta, off: .black, edge: .white, ink: .black)
        }
    }
}

/// Records the state delivered by native activation.
@MainActor
private final class ChoicePresses: NSObject {
    /// Values in the order the button delivered them.
    private(set) var values: [Bool] = []

    /// AppKit sets the choice's value before delivering its action.
    @objc func pressed(_ sender: ChoiceMarkView) {
        values.append(sender.isChecked)
    }
}
