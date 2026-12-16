package import AppKit

/// Depth-first AppKit searches in subview order. Hidden and offscreen children are included unless a test
/// explicitly checks visibility. The first match can be meaningful, for example when checking focus order.
@MainActor
package enum TestViews {
    /// The root, followed by every descendant. A window without a content view contributes nothing.
    package static func all(in root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + descendants(of: root)
    }

    /// All matches, including the root when it has the requested type.
    package static func all<T: NSView>(_ type: T.Type, in root: NSView?) -> [T] {
        all(in: root).compactMap { $0 as? T }
    }

    /// The views below the root, excluding the root itself.
    package static func descendants(of root: NSView) -> [NSView] {
        var result: [NSView] = []
        func visit(_ view: NSView) {
            result.append(view)
            view.subviews.forEach(visit)
        }
        root.subviews.forEach(visit)
        return result
    }

    /// Matches below the root, excluding the root itself.
    package static func descendants<T: NSView>(_ type: T.Type, of root: NSView) -> [T] {
        descendants(of: root).compactMap { $0 as? T }
    }

    /// Static form labels and button titles after layout. Skip editable text and entire hidden branches.
    package static func visibleWords(in root: NSView) -> [String] {
        root.layoutSubtreeIfNeeded()
        var words: [String] = []
        func visit(_ view: NSView) {
            guard !view.isHidden else { return }
            if let label = view as? NSTextField, !label.isEditable, !label.stringValue.isEmpty {
                words.append(label.stringValue)
            } else if let button = view as? NSButton, !button.title.isEmpty {
                words.append(button.title)
            }
            view.subviews.forEach(visit)
        }
        visit(root)
        return words
    }
}
