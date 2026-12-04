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
    /// The adjacent unread marker can draw across the row boundary underneath this cover.
    package var unreadLabel: CGRect = .null
    /// Whether the editor takes clicks. A saved edit's editor, left over its row until the row shows the save, takes
    /// none; the cover swallows them.
    package var takesInput = true

    /// A cover with the supplied editor and transcript palette.
    package init(editor: Editor, textColumn: CGFloat, background: NSColor, highlight: NSColor) {
        self.editor = editor
        self.textColumn = textColumn
        self.background = background
        self.highlight = highlight
        super.init(frame: .zero)
        clipsToBounds = true
        editor.wantsLayer = true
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
        let overlap = bounds.intersection(unreadLabel)
        if !overlap.isEmpty {
            let paint = NSBezierPath(rect: bounds)
            paint.append(NSBezierPath(rect: overlap))
            paint.windingRule = .evenOdd
            paint.addClip()
        }
        background.setFill()
        CGRect(x: textColumn, y: 0, width: max(bounds.width - textColumn, 0), height: bounds.height).fill()
        highlight.setFill()
        bounds.fill(using: .sourceOver)
    }

    /// The editor, while it takes input, and nothing behind it takes clicks over the cover.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        // `point` is in the clip view's coordinates, which share the cover's orientation.
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        guard bounds.contains(local) else {
            return nil
        }
        guard takesInput else {
            return self
        }
        return editor.hitTest(local) ?? self
    }

    /// The transcript exposes the editor through its own message row, once in the reading order.
    override package func accessibilityChildren() -> [Any]? {
        []
    }
}
