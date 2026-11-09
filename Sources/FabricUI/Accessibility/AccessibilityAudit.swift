package import AppKit

/// The in-process accessibility audit (ES 1.8.9, E8, C102; DESIGN.md 3.32): walks a window's accessibility tree from
/// its content view and reports every element an assistive application can act on, with what it lacks.
///
/// An element is interactive when its role is one a user operates (buttons, links, rows, cells, fields, controls)
/// or when it offers custom actions; each must have a role and a non-empty label (or title or value), and every
/// custom action must have a name. Hidden elements are skipped, as VoiceOver skips them. The walk visits only
/// elements AppKit has created, so a table contributes the rows it has loaded; tests scroll to reach the rest.
///
/// 3.32's rules on top: a label set on a control reaches the cell VoiceOver reads (`ControlAccessibility`); a titled
/// control reads its visible title, or a label whose first phrase starts it ("Members, 3" for "Members 3"); a
/// symbol-only control (an emoji's title is a symbol; a checkbox's image is its box) has a tooltip that starts with its
/// label's first phrase, the name before any state; every element has a role; an image is named and never by its
/// symbol's built-in words; a radio button sits in a named radio or tab group; a list (a table, an outline) is named;
/// no control reads a key equivalent; and every control and row that shows is reachable. SwiftUI's hosting views are
/// left out: SwiftUI builds their elements only for a connected assistive application, so the in-process walk cannot
/// see them (`swiftUIFormsPassAccessibilityAudit` is the XCUI suite's).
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
    /// The roles of a list VoiceOver names when it enters it.
    package static let listRoles: Set<NSAccessibility.Role> = [.table, .outline, .list]
    /// The roles whose title is their value, not their name (a pop-up shows its choice).
    static let valueTitledRoles: Set<NSAccessibility.Role> = [.popUpButton, .menuButton, .comboBox]
    /// The deepest level visited, far beyond any real view tree, so a cycle in custom children cannot loop.
    package static let depthLimit = 64

    /// The words VoiceOver speaks for the system symbols of DESIGN.md 2.8 when an image carries no label of its own
    /// ("lock", "go down"): a symbol's name, which 3.32.3 keeps out of every label.
    package static let symbolWords: Set<String> = Set(
        SymbolName.allCases.filter { !$0.isCustom }.compactMap { NSImage(systemSymbolName: $0.rawValue, accessibilityDescription: nil)?.accessibilityDescription }
            .filter { !$0.isEmpty })

    /// The audit of the tree below `root`.
    package static func audit(_ root: NSView?) -> AccessibilityAuditReport {
        guard let root else {
            return AccessibilityAuditReport(elements: [], findings: [.noRoot])
        }
        var walk = AuditWalk(controls: AuditWalk.controlsByCell(under: root))
        walk.visit(root, path: [String(describing: type(of: root))], depth: 0, group: nil)
        walk.findUnreachable(under: root)
        return AccessibilityAuditReport(elements: walk.elements, findings: walk.findings)
    }

    /// `text` as compared: without bidirectional isolation marks and object replacement characters, its runs of white
    /// space as one space, trimmed.
    package static func normalised(_ text: String) -> String {
        let marks: Set<Character> = ["\u{2068}", "\u{2069}", "\u{FFFC}"]
        return text.filter { !marks.contains($0) }.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// The first phrase of a label, up to its first ", ": the control's name before any state it reads.
    static func firstPhrase(of label: String) -> String {
        label.components(separatedBy: ", ").first ?? label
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
    /// The label of the radio or tab group it sits in, if any.
    package let group: String?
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
    /// A control carries `label`, but its cell, the element VoiceOver reads, does not.
    case labelNotOnCell(path: [String], label: String)
    /// A titled control reads `label` instead of its visible `title`.
    case labelIsNotTitle(path: [String], label: String, title: String)
    /// A symbol-only control's tooltip is missing or does not start with its label.
    case tooltipDoesNotStartWithLabel(path: [String], label: String, tooltip: String)
    /// An element that is not interactive has no role, or the unknown role.
    case unknownRole(path: [String])
    /// An image is exposed without a name.
    case unnamedImage(path: [String])
    /// An element reads a symbol's built-in words.
    case symbolName(path: [String], label: String)
    /// A radio button outside a named radio or tab group.
    case looseRadioButton(path: [String], label: String)
    /// A table, outline or list without a name.
    case unnamedList(path: [String], role: String)
    /// A control or row that shows is not in the accessibility tree.
    case unreachable(path: [String])
    /// An interactive element reads a key equivalent ("Bold ⌘B"), which belongs in its tooltip.
    case keyInLabel(path: [String], label: String)

    /// Where the problem is.
    package var path: [String] {
        switch self {
        case .noRoot: []
        case .missingRole(let path), .missingLabel(let path, _), .unnamedAction(let path), .labelNotOnCell(let path, _),
            .labelIsNotTitle(let path, _, _), .tooltipDoesNotStartWithLabel(let path, _, _), .unknownRole(let path), .unnamedImage(let path),
            .symbolName(let path, _), .looseRadioButton(let path, _), .unnamedList(let path, _), .unreachable(let path), .keyInLabel(let path, _):
            path
        }
    }
}

/// The state of one walk.
private struct AuditWalk {
    /// Interactive elements found.
    var elements: [AuditedElement] = []
    /// Problems found.
    var findings: [AuditFinding] = []
    /// Every object visited as an element.
    var visited: Set<ObjectIdentifier> = []
    /// The controls under the root by their cells, since a cell's way back to its control is an unowned reference.
    let controls: [ObjectIdentifier: NSControl]

    /// The radio role's spoken name, which a button that reads as a radio button carries as its role description.
    let radioDescription = NSAccessibility.Role.radioButton.description(with: nil)

    /// Visits `object` and its children inside the radio or tab group `group` (nil outside one, the empty string in
    /// an unnamed one); an object that does not answer the accessibility protocol is skipped.
    mutating func visit(_ object: Any, path: [String], depth: Int, group: String?) {
        guard depth < AccessibilityAudit.depthLimit, let node = object as? any NSAccessibilityProtocol else {
            return
        }
        if let view = object as? NSView, view.isHiddenOrHasHiddenAncestor || Self.isHostingView(view) {
            return
        }
        var group = group
        if node.isAccessibilityElement() {
            visited.insert(ObjectIdentifier(node as AnyObject))
            inspect(node, path: path, group: group)
            let role = node.accessibilityRole()
            if role == .radioGroup || role == .tabGroup {
                group = node.accessibilityLabel() ?? ""
            } else if role != .radioButton {
                group = nil
            }
        }
        for (index, child) in (node.accessibilityChildren() ?? []).enumerated() {
            visit(child, path: path + ["\(type(of: child))[\(index)]"], depth: depth + 1, group: group)
        }
    }

    /// The walk over `controls`.
    init(controls: [ObjectIdentifier: NSControl]) {
        self.controls = controls
    }

    /// Every control under `root` by its cell.
    static func controlsByCell(under root: NSView) -> [ObjectIdentifier: NSControl] {
        var found: [ObjectIdentifier: NSControl] = [:]
        var pending = [root]
        while let view = pending.popLast() {
            if let control = view as? NSControl, let cell = control.cell {
                found[ObjectIdentifier(cell)] = control
            }
            pending += view.subviews
        }
        return found
    }

    /// Whether `view` hosts SwiftUI, whose elements the in-process walk cannot see.
    static func isHostingView(_ view: NSView) -> Bool {
        NSStringFromClass(type(of: view)).contains("NSHostingView")
    }

    /// Records `node` when it is interactive, with its problems.
    mutating func inspect(_ node: any NSAccessibilityProtocol, path: [String], group: String?) {
        let role = node.accessibilityRole()
        let actions = node.accessibilityCustomActions() ?? []
        let interactive = role.map { AccessibilityAudit.interactiveRoles.contains($0) } ?? false
        let label = [node.accessibilityLabel(), node.accessibilityTitle(), node.accessibilityValue() as? String]
            .compactMap { $0 }.first { !$0.isEmpty } ?? ""
        inspectShape(node, role: role, label: label, path: path, group: group)
        guard interactive || !actions.isEmpty else {
            return
        }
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
        if label.contains(where: VoiceOverText.modifierGlyphs.contains) {
            findings.append(.keyInLabel(path: path, label: label))
        }
        inspectControl(node, role: role, path: path)
        elements.append(AuditedElement(role: role, label: label, actions: actions.map(\.name), element: node, path: path, group: group))
    }

    /// The rules on every element: a role, a name for an image and for a list, no symbol's words, and a radio button
    /// inside a named group.
    mutating func inspectShape(_ node: any NSAccessibilityProtocol, role: NSAccessibility.Role?, label: String, path: [String], group: String?) {
        let interactive = role.map { AccessibilityAudit.interactiveRoles.contains($0) } ?? false
        if !interactive && (role == nil || role == .unknown) && (node.accessibilityCustomActions() ?? []).isEmpty {
            findings.append(.unknownRole(path: path))
        }
        if role == .image {
            if label.isEmpty {
                findings.append(.unnamedImage(path: path))
            } else if AccessibilityAudit.symbolWords.contains(label) {
                findings.append(.symbolName(path: path, label: label))
            }
        }
        if let role, AccessibilityAudit.listRoles.contains(role), (node.accessibilityLabel() ?? "").isEmpty {
            findings.append(.unnamedList(path: path, role: role.rawValue))
        }
        let readsAsRadio = role == .radioButton || node.accessibilityRoleDescription() == radioDescription
        if readsAsRadio, (group ?? "").isEmpty {
            findings.append(.looseRadioButton(path: path, label: label))
        }
    }

    /// The rules on a control's cell: the control's label reached it, a titled control reads its title, and a
    /// symbol-only control's tooltip starts with its label.
    mutating func inspectControl(_ node: any NSAccessibilityProtocol, role: NSAccessibility.Role, path: [String]) {
        guard let cell = node as? NSCell, let control = controls[ObjectIdentifier(cell)] else {
            return
        }
        let own = cell.accessibilityLabel() ?? ""
        if let given = control.accessibilityLabel(), !given.isEmpty, given != own {
            findings.append(.labelNotOnCell(path: path, label: given))
        }
        guard let button = control as? NSButton else {
            return
        }
        // A button that shows only its image shows no title, whatever its title holds (AppKit's default "Button").
        let title = button.imagePosition == .imageOnly ? "" : AccessibilityAudit.normalised(button.title)
        // A title of no letters or digits (an emoji's) is no name Voice Control can say: the control reads as
        // symbol-only, its label the action and its tooltip starting with it.
        let named = title.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
        if named {
            if !own.isEmpty, !AccessibilityAudit.valueTitledRoles.contains(role), AccessibilityAudit.normalised(own) != title,
                !title.hasPrefix(AccessibilityAudit.normalised(AccessibilityAudit.firstPhrase(of: own)))
            {
                findings.append(.labelIsNotTitle(path: path, label: own, title: title))
            }
        } else if button.image != nil && button.imagePosition != .noImage || !title.isEmpty, role != .checkBox, !own.isEmpty {
            let tooltip = button.toolTip ?? ""
            if !AccessibilityAudit.normalised(tooltip).hasPrefix(AccessibilityAudit.normalised(AccessibilityAudit.firstPhrase(of: own))) {
                findings.append(.tooltipDoesNotStartWithLabel(path: path, label: own, tooltip: tooltip))
            }
        }
    }

    /// Reports every control a user operates and every table row that shows under `root` but was never visited:
    /// nothing visible is unreachable. A control hidden from VoiceOver on purpose (its cell not an element,
    /// `hideFromVoiceOver`) is not reported, and neither is anything inside a SwiftUI hosting view.
    mutating func findUnreachable(under root: NSView) {
        var pending: [(NSView, [String])] = [(root, [String(describing: type(of: root))])]
        while let (view, path) = pending.popLast() {
            if view.isHiddenOrHasHiddenAncestor || view.alphaValue == 0 || Self.isHostingView(view) {
                continue
            }
            if Self.isOperable(view), !view.visibleRect.isEmpty, !isReached(view) {
                findings.append(.unreachable(path: path))
            }
            for (index, subview) in view.subviews.enumerated() {
                pending.append((subview, path + ["\(type(of: subview))[\(index)]"]))
            }
        }
    }

    /// Whether `view` is a control a user operates or a table row.
    static func isOperable(_ view: NSView) -> Bool {
        switch view {
        case let field as NSTextField: field.isEditable
        case is NSButton, is NSSlider, is NSSegmentedControl, is NSStepper, is NSTableRowView: true
        default: false
        }
    }

    /// Whether `view` was visited, or its cell was, or it is hidden from VoiceOver on purpose.
    func isReached(_ view: NSView) -> Bool {
        if visited.contains(ObjectIdentifier(view)) {
            return true
        }
        if let cell = (view as? NSControl)?.cell {
            return visited.contains(ObjectIdentifier(cell)) || !cell.isAccessibilityElement()
        }
        return !view.isAccessibilityElement()
    }
}
