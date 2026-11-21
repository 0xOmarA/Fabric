package import AppKit

/// The cover over an edited message: the base surface under the text column, and the edit highlight across the row.
package final class InlineEditCover<Editor: NSView>: NSView {
    /// The editor.
    package let editor: Editor
    /// Whether the editor had the keyboard focus when the cover was hidden, so it takes it back when shown.
    package var refocus = false
    /// The leading edge of the text column.
    private let textColumn: CGFloat
    /// The card colour that hides the original text.
    private let background: NSColor
    /// The edit highlight over the entire row.
    private let highlight: NSColor

    /// A cover with the supplied editor and transcript palette.
    package init(editor: Editor, textColumn: CGFloat, background: NSColor, highlight: NSColor) {
        self.editor = editor
        self.textColumn = textColumn
        self.background = background
        self.highlight = highlight
        super.init(frame: .zero)
        addSubview(editor)
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Rows count from the top, as the table does.
    override package var isFlipped: Bool {
        true
    }

    /// The card under the text column, then the row's yellow across the whole row.
    override package func draw(_ dirtyRect: NSRect) {
        background.setFill()
        CGRect(x: textColumn, y: 0, width: max(bounds.width - textColumn, 0), height: bounds.height).fill()
        highlight.setFill()
        bounds.fill(using: .sourceOver)
    }

    /// The editor, and nothing behind it takes clicks over the cover.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        // `point` is in the clip view's coordinates, which share the cover's orientation.
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        guard bounds.contains(local) else {
            return nil
        }
        return editor.hitTest(local) ?? self
    }

    /// The transcript exposes the editor through its own message row, once in the reading order.
    override package func accessibilityChildren() -> [Any]? {
        []
    }
}
