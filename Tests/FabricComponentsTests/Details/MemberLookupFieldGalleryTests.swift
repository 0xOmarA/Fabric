import AppKit
import FabricComponents
import Testing

/// The member search preserves the native editor's lane across light and dark.
@MainActor
struct MemberLookupFieldGalleryTests {
    /// Editing and clearing a query keep the 36 pt field's text clear of its cancel button.
    @Test(arguments: [false, true], ComponentGalleryAppearance.allCases)
    func memberSearchSharesItsEditorAndPlaceholderInsets(containsQuery: Bool, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let field = MemberLookupField(
            editorFont: .systemFont(ofSize: 15),
            palette: { _ in .init(ink: .labelColor, fill: .windowBackgroundColor, edge: .separatorColor, placeholder: .placeholderTextColor) },
            magnifier: { _ in nil })
        field.placeholderString = "Find members"
        field.stringValue = containsQuery ? "mara" : ""
        let size = CGSize(width: 300, height: 36)

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in field })
        let cancel = MemberLookupFieldMetrics.cancelFrame(in: field.bounds)
        let editor = MemberLookupFieldMetrics.editorFrame(in: field.bounds, lineHeight: 18, cancel: cancel)

        // Assert
        #expect(bitmap.pixelsHigh == 72)
        #expect(field.placeholderAttributedString?.string == "Find members")
        #expect(field.stringValue == (containsQuery ? "mara" : ""))
        #expect(editor.minX == 35 && editor.maxX == 270)
        #expect(cancel == CGRect(x: 274, y: 10, width: 16, height: 16))
        #expect(field.focusRingMaskBounds.size == size)
    }
}
