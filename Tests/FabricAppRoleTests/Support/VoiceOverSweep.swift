import AppKit
import FabricUI
import Testing

/// DESIGN.md 3.32's VoiceOver sweep over a window the production composition built: FabricUI's `AccessibilityAudit`
/// from the window's frame view (so the toolbar is read with the content), the system's own window widgets aside, and
/// what VoiceOver reads of each element, for a test to check labels, groups and selection.
@MainActor
enum VoiceOverSweep {
    /// The window's frame view, the root of the tree that holds the toolbar beside the content view, found as the view
    /// the content view shares with the close button; the content view for a window without a titlebar.
    static func root(of window: NSWindow) -> NSView? {
        guard let content = window.contentView else {
            return nil
        }
        if let close = window.standardWindowButton(.closeButton), let root = content.ancestorShared(with: close) {
            return root
        }
        return content
    }

    /// The audit of `window`.
    static func report(of window: NSWindow?) -> AccessibilityAuditReport {
        AccessibilityAudit.audit(window.flatMap(root(of:)))
    }

    /// The audit's findings for `window` as text, the system's own parts aside: the traffic lights (`_NSTheme`
    /// classes, which offscreen answer no label), the item viewer AppKit wraps the toolbar's band in, whose "Remove
    /// from toolbar" action AppKit adds on its own, and a scroller's arrows and pages, which VoiceOver names by role.
    static func findings(of window: NSWindow?) -> [String] {
        report(of: window).findings.filter { !isSystems($0) }.map { "\($0)" }
    }

    /// Whether `finding` is about a part the system draws and names.
    static func isSystems(_ finding: AuditFinding) -> Bool {
        let last = finding.path.last ?? ""
        return ["_NSTheme", "NSToolbarItemViewer", "NSThemeWidget", "NSAccessibilityScrollerPart"].contains { last.hasPrefix($0) }
    }

    /// Every interactive element of `window` VoiceOver reads, by its label without isolation marks.
    static func labels(of window: NSWindow?) -> [String] {
        report(of: window).elements.map { AccessibilityAudit.normalised($0.label) }
    }

    /// The interactive elements of `window` inside the radio or tab group named `group`, in reading order.
    static func members(of group: String, in window: NSWindow?) -> [AuditedElement] {
        report(of: window).elements.filter { $0.group == group }
    }

    /// Whether VoiceOver reads `element` as selected: its value is 1.
    static func isSelected(_ element: AuditedElement) -> Bool {
        (element.element.accessibilityValue() as? NSNumber)?.intValue == 1
    }

    /// The label of every element of `window` whose role is `role`, interactive or not, in tree order.
    static func labels(of role: NSAccessibility.Role, in window: NSWindow?) -> [String] {
        elements(of: window).filter { $0.accessibilityRole() == role }.map { AccessibilityAudit.normalised($0.accessibilityLabel() ?? "") }
    }

    /// Every element of `window` VoiceOver can reach, interactive or not, in tree order.
    static func elements(of window: NSWindow?) -> [any NSAccessibilityProtocol] {
        guard let root = window.flatMap(root(of:)) else {
            return []
        }
        var found: [any NSAccessibilityProtocol] = []
        var pending: [Any] = [root]
        while !pending.isEmpty {
            let object = pending.removeFirst()
            guard let node = object as? any NSAccessibilityProtocol else {
                continue
            }
            if let view = object as? NSView, view.isHiddenOrHasHiddenAncestor {
                continue
            }
            if node.isAccessibilityElement() {
                found.append(node)
            }
            pending.insert(contentsOf: node.accessibilityChildren() ?? [], at: 0)
        }
        return found
    }
}
