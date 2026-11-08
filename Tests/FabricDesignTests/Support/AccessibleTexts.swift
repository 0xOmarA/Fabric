import AppKit
import Foundation

/// The words a window's views give VoiceOver, read from its accessibility tree: what SwiftUI and AppKit report the
/// view is drawing, the same on every run. The design tests read a form's listing and offer through this rather than
/// through text recognition of the picture, which misread white-on-green "Join All" and "Knock Club" under a loaded
/// machine (DESIGN.md 5.6's no-flaky rule); the picture's own checks stay on the PNG.
@MainActor
enum AccessibleTexts {
    /// One element's words: its role and the first non-empty of its label, title and string value.
    struct Element: Equatable, Sendable {
        /// The role.
        let role: NSAccessibility.Role?
        /// The words.
        let text: String
    }

    /// The deepest level visited, far beyond any real view tree.
    static let depthLimit = 64

    /// Every element under `root` that carries words, in tree order; hidden views and their subtrees are skipped.
    static func elements(under root: NSView) -> [Element] {
        var found: [Element] = []
        visit(root, depth: 0, into: &found)
        return found
    }

    /// The words of every element under `root`, in tree order.
    static func texts(under root: NSView) -> [String] {
        elements(under: root).map(\.text)
    }

    /// Visits `object` and its children.
    private static func visit(_ object: Any, depth: Int, into found: inout [Element]) {
        guard depth < depthLimit, let node = object as? any NSAccessibilityProtocol else {
            return
        }
        if let view = object as? NSView, view.isHiddenOrHasHiddenAncestor {
            return
        }
        let words = [node.accessibilityLabel(), node.accessibilityTitle(), node.accessibilityValue() as? String].compactMap { $0 }.first { !$0.isEmpty }
        if let words {
            found.append(Element(role: node.accessibilityRole(), text: words))
        }
        for child in node.accessibilityChildren() ?? [] {
            visit(child, depth: depth + 1, into: &found)
        }
    }
}
