package import AppKit

/// Measures and opens a small read-only utility window.
@MainActor
package enum ReferenceWindow {
    /// The Help window's initial content size.
    package static let helpSize = CGSize(width: 480, height: 560)

    /// The event source viewer's initial content size.
    package static let sourceSize = CGSize(width: 560, height: 480)

    /// Builds a native window with an independently resizable reading surface.
    package static func make(title: String, content: NSView, size: CGSize) -> NSWindow {
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.contentView = content
        return window
    }
}

/// A read-only, selectable source document showing the original text without transformation.
package final class ReferenceTextView: NSScrollView {
    /// The selectable body, held over updates to its text.
    private let body: NSTextView

    /// The content scrolls vertically and can be selected and copied.
    package init(text: String, title: String, font: NSFont, size: CGSize) {
        let frame = CGRect(origin: .zero, size: size)
        body = NSTextView(frame: frame)
        super.init(frame: frame)
        hasVerticalScroller = true
        autoresizingMask = [.width, .height]
        body.isEditable = false
        body.isSelectable = true
        body.isRichText = false
        body.font = font
        body.autoresizingMask = [.width]
        body.string = text
        body.setAccessibilityLabel(title)
        documentView = body
    }

    /// The reading view is built with its document.
    package required init?(coder: NSCoder) { nil }
}
