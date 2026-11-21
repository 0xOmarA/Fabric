package import AppKit

/// Fills a list viewport with either its current content or a state occupying the same bounds.
package final class ListContentHost: NSView {
    /// The native sidebar's proposal before the split view has provided a size.
    nonisolated package static let sidebarSize = CGSize(width: 260, height: 600)
    /// The content view stays mounted while a replacement is shown.
    private let content: NSView
    /// The current state or alternate list.
    private var replacement: NSView?

    /// A viewport for one list and its alternate content.
    package init(content: NSView, size: CGSize = .zero) {
        self.content = content
        super.init(frame: CGRect(origin: .zero, size: size))
        addSubview(content)
        content.frame = bounds
    }

    /// The controller supplies the list and any replacement.
    package required init?(coder: NSCoder) { nil }

    /// Retains the original list's selection and scroll position while a different view is visible.
    package func show(_ replacement: NSView?) {
        guard self.replacement !== replacement else { return }
        self.replacement?.removeFromSuperview()
        self.replacement = replacement
        if let replacement {
            addSubview(replacement)
            replacement.frame = bounds
        }
        content.isHidden = replacement != nil
        needsLayout = true
    }

    /// Both states occupy the full available rectangle.
    package override func layout() {
        super.layout()
        content.frame = bounds
        replacement?.frame = bounds
    }
}
