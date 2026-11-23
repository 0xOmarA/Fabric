import AppKit
import FabricComponents
import Testing

/// The kit's editor-line cell draws a large face's prompt and resting text on the line the field editor types on.
@MainActor
struct EditorLineFieldCellGalleryTests {
    /// An empty 18 pt field shows its prompt and a filled one its text, both on one line beside a label; the prompt is
    /// what assistive clients read, and a cell with no prompt reads none.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func promptAndTextShareTheEditorLine(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 320, height: 72)
        let dark = appearance == .dark || appearance == .increasedDark
        let ink: NSColor = dark ? .white : .black
        let root = ActivityCardField(fill: dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.98, alpha: 1))
        root.frame = CGRect(origin: .zero, size: size)
        let font = NSFont.systemFont(ofSize: 18)
        let fields = (0..<2).map { _ in LineField(frame: .zero) }
        for (index, field) in fields.enumerated() {
            let label = NSTextField(labelWithString: "To:")
            label.font = font
            label.textColor = ink
            label.sizeToFit()
            label.frame.origin = CGPoint(x: 12, y: size.height - 36 * CGFloat(index + 1) + 6)
            field.font = font
            field.textColor = ink
            field.isBordered = false
            field.drawsBackground = false
            let line = SetupEditorLine.height(of: font)
            field.frame = CGRect(x: label.frame.maxX + 6, y: (label.frame.midY - line / 2).rounded(), width: 240, height: line)
            root.addSubview(label)
            root.addSubview(field)
        }
        let promptInk = ink.withAlphaComponent(0.5)

        // Act
        let empty = try #require(fields[0].cell as? EditorLineFieldCell)
        empty.prompt = NSAttributedString(string: "Name or @user:example.org", attributes: [.font: font, .foregroundColor: promptInk])
        fields[1].stringValue = "Heron Reed"
        let filled = try #require(fields[1].cell as? EditorLineFieldCell)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in root })
        try RowsGalleryArtifact.write(bitmap, named: "editor-line-field", appearance: appearance)

        // Assert
        #expect(empty.accessibilityPlaceholderValue() == "Name or @user:example.org")
        #expect(filled.accessibilityPlaceholderValue() == nil && filled.prompt.length == 0)
    }

    /// A field whose cell is the kit's editor-line cell.
    private final class LineField: NSTextField {
        /// The kit's cell.
        override class var cellClass: AnyClass? {
            get { EditorLineFieldCell.self }
            set {}
        }
    }
}
