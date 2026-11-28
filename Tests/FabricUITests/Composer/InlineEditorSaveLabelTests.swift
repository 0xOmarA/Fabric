import AppKit
import FabricComponents
import Testing

@testable import FabricUI

/// The inline editor's Save draws its label on the line Cancel's stands on whether it is enabled or not (N28F-1: the
/// emptied editor's disabled Save drew its word 6 pt above its pill's middle).
@MainActor
struct InlineEditorSaveLabelTests {
    /// Mistake: the disabled title drawn from the top of its frame, not centred as AppKit centres the enabled one.
    @Test(arguments: [ComponentGalleryAppearance.light, .dark])
    func aDisabledSavesLabelStandsWhereAnEnabledOnesDoes(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: InlineEditorButton.minimumWidth, height: ComposerTextActionMetrics.height)
        let draw = { (enabled: Bool) in
            ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
                let save = InlineEditorButton(title: "Save", style: .primary)
                save.isEnabled = enabled
                return save
            }
        }

        // Act
        let enabled = try #require(draw(true))
        let disabled = try #require(draw(false))
        let enabledInk = try #require(Self.inkRows(of: enabled))
        let disabledInk = try #require(Self.inkRows(of: disabled))

        // Assert
        let enabledMiddle = Double(enabledInk.lowerBound + enabledInk.upperBound) / 2
        let disabledMiddle = Double(disabledInk.lowerBound + disabledInk.upperBound) / 2
        #expect(abs(enabledMiddle - disabledMiddle) <= 1, "enabled ink rows \(enabledInk), disabled \(disabledInk)")
    }

    /// The first and last pixel rows where the middle third of `bitmap` holds a pixel unlike the fill at its row's
    /// middle-left, which is the label's ink.
    static func inkRows(of bitmap: NSBitmapImageRep) -> ClosedRange<Int>? {
        let width = bitmap.pixelsWide
        var rows: [Int] = []
        for y in 0..<bitmap.pixelsHigh {
            guard let fill = bitmap.colorAt(x: width / 10, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB) else { continue }
            let differs = (width / 3..<(2 * width / 3)).contains { x in
                guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return abs(pixel.redComponent - fill.redComponent) + abs(pixel.greenComponent - fill.greenComponent)
                    + abs(pixel.blueComponent - fill.blueComponent) > 0.3
            }
            if differs { rows.append(y) }
        }
        guard let first = rows.first, let last = rows.last else { return nil }
        return first...last
    }
}
