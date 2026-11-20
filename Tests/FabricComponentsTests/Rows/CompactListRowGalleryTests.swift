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

    /// A passive label is spoken once. An option keeps text decoration separate from its own action.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func passiveAndChosenRowsShowTheirTextWithoutSharingAnAction(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let passive = CompactListRowView(variant: .poll, spoken: "A bird, 09:00")
        let chosen = CompactListRowView(variant: .recipient)
        let selection = NSColor(srgbRed: 0.16, green: 0.35, blue: 0.75, alpha: 1)
        let font = NSFont.systemFont(ofSize: 13)
        for row in [passive, chosen] {
            row.title.stringValue = "A bird"
            row.title.font = font
            row.detail.stringValue = "09:00"
            row.detail.font = font
        }
        chosen.selection = selection

        // Act
        let plainBitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 144, height: 28), appearance: appearance) { _ in passive })
        let selectedBitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 144, height: 32), appearance: appearance) { _ in chosen })
        let plain = try #require(plainBitmap.cgImage)
        let selected = try #require(selectedBitmap.cgImage)
        let plainBytes = try #require(plain.dataProvider?.data as Data?)
        let selectionBytes = try #require(selected.dataProvider?.data as Data?)

        // Assert
        #expect(plainBytes[plain.bytesPerRow + 3] == 0)
        #expect(selectionBytes[selected.bytesPerRow + 3] == 255)
        #expect(passive.accessibilityRole() == .staticText)
        #expect(passive.accessibilityLabel() == "A bird, 09:00")
        #expect(!passive.title.isAccessibilityElement())
        #expect(!chosen.isAccessibilityElement())
    }
}
