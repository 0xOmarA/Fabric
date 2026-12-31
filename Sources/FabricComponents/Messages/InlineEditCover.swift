package import AppKit

/// Covers the original words while leaving the portrait and pin attribution in place.
package final class InlineEditCover<Editor: NSView>: FlippedProgrammaticView {
    package let editor: Editor
    /// Whether the editor had the keyboard focus when the cover was hidden, so it takes it back when shown.
    package var refocus = false
    /// The leading edge of the text column.
    private let textColumn: CGFloat
    /// The card colour that hides the original text.
    private let background: NSColor
    package var headingHeight: CGFloat = 0
    package var rowTint: NSColor?
    /// The adjacent unread marker can draw across the row boundary underneath this cover.
    package var unreadLabel: CGRect = .null
    /// Whether the editor takes clicks. A saved edit's editor, left over its row until the row shows the save, takes
    /// none; the cover swallows them.
    package var takesInput = true

    /// A cover with the supplied editor and transcript palette.
    package init(editor: Editor, textColumn: CGFloat, background: NSColor) {
        self.editor = editor
        self.textColumn = textColumn
        self.background = background
        super.init(frame: .zero)
        clipsToBounds = true
        editor.wantsLayer = true
        addSubview(editor)
        setAccessibilityElement(false)
    }

    /// Continue the row's colour under the editor without painting over the picture or label.
    override package func draw(_ dirtyRect: NSRect) {
        let overlap = bounds.intersection(unreadLabel)
        if !overlap.isEmpty {
            let paint = NSBezierPath(rect: bounds)
            paint.append(NSBezierPath(rect: overlap))
            paint.windingRule = .evenOdd
            paint.addClip()
        }
        let rtl = userInterfaceLayoutDirection == .rightToLeft
        let covered = CGRect(x: rtl ? 0 : textColumn, y: headingHeight,
                             width: max(bounds.width - textColumn, 0), height: max(0, bounds.height - headingHeight))
        background.setFill()
        covered.fill()
        if let rowTint {
            rowTint.setFill()
            covered.fill(using: .sourceOver)
        }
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
