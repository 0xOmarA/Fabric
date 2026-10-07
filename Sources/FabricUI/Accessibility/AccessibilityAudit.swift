package import AppKit

/// The in-process accessibility audit (ES 1.8.9, E8, C102): walks a window's accessibility tree from its content
/// view and reports every element an assistive application can act on, with what it lacks.
///
/// An element is interactive when its role is one a user operates (buttons, links, rows, cells, fields, controls)
/// or when it offers custom actions; each must have a role and a non-empty label (or title or value), and every
/// custom action must have a name. Hidden elements are skipped, as VoiceOver skips them. The walk visits only
/// elements AppKit has created, so a table contributes the rows it has loaded; tests scroll to reach the rest.
///
/// ```swift
/// let report = AccessibilityAudit.audit(window.contentView)
/// #expect(report.findings.isEmpty)
/// ```
package enum AccessibilityAudit {
    /// The roles a user operates directly.
    package static let interactiveRoles: Set<NSAccessibility.Role> = [
        .button, .link, .row, .cell, .checkBox, .radioButton, .popUpButton, .menuButton, .textField, .textArea, .slider,
        .comboBox, .incrementor, .disclosureTriangle, .tabGroup,
    ]
    /// The deepest level visited, far beyond any real view tree, so a cycle in custom children cannot loop.
    package static let depthLimit = 64

    /// The audit of the tree below `root`.
    package static func audit(_ root: NSView?) -> AccessibilityAuditReport {
        guard let root else {
            return AccessibilityAuditReport(elements: [], findings: [.noRoot])
        }
        var walk = AuditWalk()
        walk.visit(root, path: [String(describing: type(of: root))], depth: 0)
        return AccessibilityAuditReport(elements: walk.elements, findings: walk.findings)
    }
}

/// What one audit found.
package struct AccessibilityAuditReport {
    /// Every interactive element visited, in tree order.
    package let elements: [AuditedElement]
    /// Every problem found.
    package let findings: [AuditFinding]
}

/// One interactive element as the audit saw it.
package struct AuditedElement {
    /// Its role.
    package let role: NSAccessibility.Role?
    /// Its label, title or value, whichever it carries.
    package let label: String
    /// The names of its custom actions.
    package let actions: [String]
    /// The element itself, for a test to perform an action on.
    package let element: any NSAccessibilityProtocol
    /// Where it sits: the type names from the root down.
    package let path: [String]
}

/// A problem the audit found.
nonisolated package enum AuditFinding: Equatable {
    /// There was no view to audit.
    case noRoot
    /// An interactive element has no role.
    case missingRole(path: [String])
    /// An interactive element has no label, title or value.
    case missingLabel(path: [String], role: String)
    /// A custom action has no name.
    case unnamedAction(path: [String])
}

/// The state of one walk.
private struct AuditWalk {
    /// Interactive elements found.
    var elements: [AuditedElement] = []
    /// Problems found.
    var findings: [AuditFinding] = []

    /// Visits `object` and its children; an object that does not answer the accessibility protocol is skipped.
    mutating func visit(_ object: Any, path: [String], depth: Int) {
        guard depth < AccessibilityAudit.depthLimit, let node = object as? any NSAccessibilityProtocol else {
            return
        }
        if let view = object as? NSView, view.isHiddenOrHasHiddenAncestor {
            return
        }
        if node.isAccessibilityElement() {
            inspect(node, path: path)
        }
        for (index, child) in (node.accessibilityChildren() ?? []).enumerated() {
            visit(child, path: path + ["\(type(of: child))[\(index)]"], depth: depth + 1)
        }
    }

    /// Records `node` when it is interactive, with its problems.
    mutating func inspect(_ node: any NSAccessibilityProtocol, path: [String]) {
        let role = node.accessibilityRole()
        let actions = node.accessibilityCustomActions() ?? []
        let interactive = role.map { AccessibilityAudit.interactiveRoles.contains($0) } ?? false
        guard interactive || !actions.isEmpty else {
            return
        }
        let label = [node.accessibilityLabel(), node.accessibilityTitle(), node.accessibilityValue() as? String]
            .compactMap { $0 }.first { !$0.isEmpty } ?? ""
        guard let role else {
            findings.append(.missingRole(path: path))
            return
        }
        if label.isEmpty {
            findings.append(.missingLabel(path: path, role: role.rawValue))
        }
        if actions.contains(where: { $0.name.isEmpty }) {
            findings.append(.unnamedAction(path: path))
        }
        elements.append(AuditedElement(role: role, label: label, actions: actions.map(\.name), element: node, path: path))
    }
}
