import AppKit
import FabricComponents
import Testing

/// Geometry, selection and accessibility of the compact list rows.
@MainActor
struct CompactListRowGalleryTests {
    /// Distinct placements exercise both fixed and flowing trailing text.
    nonisolated static let variants: [CompactListRowVariant] = [.poll, .reaction(scroller: 16), .receipt(scroller: 16), .recipient, .completion]

    /// The title gives up space to a trailing timestamp without overlapping its picture or leaving the scroller gutter.
    @Test(arguments: CompactListRowGalleryTests.variants)
    func longLabelsRespectTheCurrentRowsTrailingSpace(variant: CompactListRowVariant) {
        // Arrange
        let bounds = CGRect(x: 0, y: 0, width: 144, height: variant.height)

        // Act
        let left = variant.frames(in: bounds, role: .entry, hasLeading: true, titleWidth: 500, detailWidth: 86, rtl: false)
        let right = variant.frames(in: bounds, role: .entry, hasLeading: true, titleWidth: 500, detailWidth: 86, rtl: true)

        // Assert
        if case .receipt = variant {
            #expect(left.leading.width == 28 && left.leading.height == 28)
            #expect(left.leading.maxX + 10 == left.title.minX)
        } else {
            #expect(left.leading.width == 20 && left.leading.height == 20)
            #expect(left.leading.maxX + 8 == left.title.minX)
        }
        #expect(left.detail.isEmpty || left.title.maxX <= left.detail.minX)
        #expect(left.detail.isEmpty || left.detail.maxX <= 132)
        if case .reaction = variant {
            #expect(left.detail.maxX <= 114)
        }
        #expect(right.leading.maxX + left.leading.minX == bounds.width)
        #expect(right.title.maxX + left.title.minX == bounds.width)
    }

    /// The pointer's face is visible both over a keyboard selection and on an otherwise idle recipient.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func holdingARecipientPreservesTheKeyboardSelection(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let row = CompactListRowView(variant: .recipient)
        let size = CGSize(width: 144, height: CompactListRowVariant.recipient.height)
        let blue = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)
        let shade = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 0.25)

        // Act
        row.pressedFill = shade
        let pressed = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })
        row.selection = blue
        let heldSelection = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })
        row.pressedFill = nil
        let released = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })
        let face = try #require(pressed.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB))
        let mixed = try #require(heldSelection.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB))
        let selection = try #require(released.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB))

        // Assert
        #expect(size.height == 32)
        #expect(abs(face.alphaComponent - 0.25) < 0.02 && face.redComponent > 0.9)
        #expect(mixed.redComponent > 0.15 && mixed.blueComponent > 0.5)
        #expect(selection.redComponent < 0.02 && selection.blueComponent > 0.9)
    }

    /// A passive label is spoken once. An option keeps text decoration separate from its own action.
    @Test(arguments: CompactListRowGalleryTests.variants, ComponentGalleryAppearance.allCases)
    func passiveAndChosenRowsShowTheirTextWithoutSharingAnAction(
        variant: CompactListRowVariant, appearance: ComponentGalleryAppearance
    ) throws {
        // Arrange
        let isChoice = variant == .recipient || variant == .completion
        let spoken = isChoice ? nil : "A bird, 09:00"
        let row = CompactListRowView(variant: variant, spoken: spoken)
        let selection = NSColor(srgbRed: 0.16, green: 0.35, blue: 0.75, alpha: 1)
        let font = NSFont.systemFont(ofSize: 13)
        let size = CGSize(width: 144, height: variant.height)
        row.title.stringValue = "A bird"
        row.title.font = font
        row.detail.stringValue = "09:00"
        row.detail.font = font

        // Act
        let plainBitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })
        let plain = try #require(plainBitmap.cgImage)
        let plainBytes = try #require(plain.dataProvider?.data as Data?)
        row.selection = isChoice ? selection : nil
        let currentBitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in row })
        let current = try #require(currentBitmap.cgImage)
        let currentBytes = try #require(current.dataProvider?.data as Data?)

        // Assert
        #expect(plainBytes[plain.bytesPerRow + 3] == 0)
        #expect(currentBytes[current.bytesPerRow + 3] == (isChoice ? 255 : 0))
        #expect(row.isAccessibilityElement() == !isChoice)
        #expect(row.accessibilityLabel() == spoken)
        if !isChoice {
            #expect(row.accessibilityRole() == .staticText)
        }
        #expect(!row.title.isAccessibilityElement())
        #expect(!row.detail.isAccessibilityElement())
    }
}
