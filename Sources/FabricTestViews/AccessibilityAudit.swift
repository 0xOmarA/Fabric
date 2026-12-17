package import AppKit
internal import FabricComponents

/// The in-process accessibility audit (ES 1.8.9, E8, C102; DESIGN.md 3.32): walks a window's accessibility tree from
/// its content view and reports every element an assistive application can act on, with what it lacks.
///
/// An element is interactive when its role is one a user operates (buttons, links, rows, cells, fields, controls)
/// or when it offers custom actions; each must have a role and a non-empty label (or title or value), and every
/// custom action must have a name. Hidden elements are skipped, as VoiceOver skips them. The walk visits only
/// elements AppKit has created, so a table contributes the rows it has loaded; tests scroll to reach the rest.
///
/// 3.32's rules on top (3.32.8 lists them): a label or a role set on a control reaches the cell VoiceOver reads
/// (`ControlAccessibility`); a titled control reads its visible title (its title, or the words it draws in a label inside
/// it), or a label whose first phrase starts it ("Members, 3" for "Members 3"); a symbol-only control (an emoji's title is
/// a symbol; a checkbox's image is its box) has a tooltip that starts with its label's first phrase, the name before any
/// state; every element has a role; an image is named and never by its symbol's built-in words; a radio button sits in a
/// named radio or tab group; a list (a table, an outline) is named; no control ends its label with a key equivalent; and
/// every visible control and row is reachable on its own or through a message's actions.
/// SwiftUI creates its elements only for a connected assistive application. SwiftUIFormsAccessibilityTests
/// connects a client for that walk.
///
/// ```swift
/// let report = AccessibilityAudit.audit(window.contentView)
/// #expect(report.findings.isEmpty)
/// ```
@MainActor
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

    /// The type-name prefixes of the parts the system draws and names itself, which are not Fabric's to judge: the
    /// traffic lights (`_NSTheme` classes and `NSThemeWidget`, which offscreen answer no label), the item viewer AppKit
    /// wraps a toolbar item in, whose "Remove from toolbar" action AppKit adds on its own, and a scroller's arrows and
    /// pages, which VoiceOver names by role. The VoiceOver sweep and the render matrix's audit both leave them out
    /// through `isSystemPart`, so the two read the same findings.
    package static let systemPartPrefixes = ["_NSTheme", "NSToolbarItemViewer", "NSThemeWidget", "NSAccessibilityScrollerPart"]

    /// Whether `finding` is about a part the system draws and names (`systemPartPrefixes`).
    package static func isSystemPart(_ finding: AuditFinding) -> Bool {
        isSystemPart(named: finding.path.last ?? "")
    }

    /// Whether a view or element of the type named `name` (a path step, "NSThemeWidget[2]", or a class name) is a
    /// part the system draws and names.
    package static func isSystemPart(named name: String) -> Bool {
        systemPartPrefixes.contains { name.hasPrefix($0) }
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
    /// A control carries `role`, but its cell, the element VoiceOver reads, keeps another (a pop-up read as a button).
    case roleNotOnCell(path: [String], role: String)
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
    /// A control's label ends in a key equivalent ("Bold ⌘B"), which belongs in its tooltip.
    case keyInLabel(path: [String], label: String)
    /// A table's row view or cell view is an element itself, or names itself: out of process AppKit serves it as the
    /// row's cell, whose press answers failure although it acts, and which reads its name again over what it holds. The
    /// row is read and pressed through a `RowPressTarget` inside it instead.
    case elementIsTableCell(path: [String], label: String)

    /// Where the problem is.
    package var path: [String] {
        switch self {
        case .noRoot: []
        case .missingRole(let path), .missingLabel(let path, _), .unnamedAction(let path), .labelNotOnCell(let path, _), .roleNotOnCell(let path, _),
            .labelIsNotTitle(let path, _, _), .tooltipDoesNotStartWithLabel(let path, _, _), .unknownRole(let path), .unnamedImage(let path),
            .symbolName(let path, _), .looseRadioButton(let path, _), .unnamedList(let path, _), .unreachable(let path), .keyInLabel(let path, _),
            .elementIsTableCell(let path, _):
            path
        }
    }
}

/// The state of one walk.
@MainActor
private struct AuditWalk {
    /// Interactive elements found.
    var elements: [AuditedElement] = []
    /// Problems found.
    var findings: [AuditFinding] = []
    /// Every object visited as an element.
    var visited: Set<ObjectIdentifier> = []
    /// Rows whose actions were actually exposed, directly or through a table cell.
    var rowsWithActions: [NSView] = []
    /// The views the walk met as tables' cells: row views and the cell views in them.
    var tableCells: Set<ObjectIdentifier> = []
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
        if let cell = object as? NSView, isTableCell(cell) {
            // AppKit serves the row view (or the row's cell view) as the row's cell, whether or not it is an element.
            visited.insert(ObjectIdentifier(cell))
            let named = cell.accessibilityLabel() ?? ""
            if node.isAccessibilityElement() || !named.isEmpty {
                findings.append(.elementIsTableCell(path: path, label: named))
            }
        }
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
        for (index, child) in children(of: object, node).enumerated() {
            visit(child, path: path + ["\(type(of: child))[\(index)]"], depth: depth + 1, group: group)
        }
    }

    /// The children VoiceOver reaches under `node`. A table's are its rows, as AppKit serves them out of process: the
    /// row views it has loaded, in row order, each the row's cell or holding the row's cell views, which the walk notes
    /// as the table's cells. In process AppKit's table answers no children, and a table answering its row views itself
    /// read as empty out of process, so the walk reads tables the way an assistive application is served them.
    mutating func children(of object: Any, _ node: any NSAccessibilityProtocol) -> [Any] {
        guard let table = object as? NSTableView else {
            return node.accessibilityChildren() ?? []
        }
        var rows: [Int: NSTableRowView] = [:]
        table.enumerateAvailableRowViews { view, row in
            rows[row] = view
        }
        for (row, view) in rows {
            let cells = (0..<table.numberOfColumns).compactMap { table.view(atColumn: $0, row: row, makeIfNecessary: false) }
            // The row's cells are its cell views; a row without any is served with the row view as its one cell. A row
            // view whose row holds cell views is served to no assistive application at all.
            visited.insert(ObjectIdentifier(view))
            if cells.isEmpty {
                tableCells.insert(ObjectIdentifier(view))
            }
            for cell in cells {
                tableCells.insert(ObjectIdentifier(cell))
            }
        }
        let served = rows.keys.sorted().compactMap { rows[$0] } as [Any]
        let others = (node.accessibilityChildren() ?? []).filter { !($0 is NSTableRowView) }
        return served + others
    }

    /// Whether `view` is what AppKit serves as a table row's cell: a view the table placed in a row as its cell view, or
    /// the row view of a row that has none, as the walk noted them while listing the table's rows.
    func isTableCell(_ view: NSView) -> Bool {
        tableCells.contains(ObjectIdentifier(view))
    }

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
        if !actions.isEmpty {
            if let source = (node as? MessageAccessibilityCell)?.source as? NSView {
                rowsWithActions.append(source)
            } else if let row = node as? TranscriptRowChrome {
                rowsWithActions.append(row)
            }
        }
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
        // Only a control's own words end in a key it answers: a row's label is the user's content ("press ⌘K" in a
        // message, a conversation named with ⇧), never a key equivalent.
        if node is NSCell, Self.endsWithKey(label) {
            findings.append(.keyInLabel(path: path, label: label))
        }
        inspectControl(node, role: role, path: path)
        elements.append(AuditedElement(role: role, label: label, actions: actions.map(\.name), element: node, path: path, group: group))
    }

    /// Whether `text` ends in a key equivalent as Fabric writes one: a last word of one or more modifier glyphs and then
    /// one character or a key's name ("Bold ⌘B", "Send ⇧Return"). A glyph inside the words ("press ⌘K to search", a
    /// conversation named "⇧ club") is not a key the control reads.
    private static func endsWithKey(_ text: String) -> Bool {
        let modifierGlyphs: Set<Character> = ["⌘", "⌥", "⇧", "⌃"]
        let keyNames = ["Return", "Enter", "Delete", "Tab", "Space", "Esc", "Escape", "Home", "End", "↑", "↓", "←", "→"]
        let words = text.split(whereSeparator: \.isWhitespace)
        guard let word = words.last else {
            return false
        }
        let key = String(word.drop { modifierGlyphs.contains($0) })
        guard key.count < word.count, let first = key.first else {
            return false
        }
        if key.count == 1 {
            return !modifierGlyphs.contains(first)
        }
        let function = first == "F" && key.count <= 3 && key.dropFirst().allSatisfy(\.isASCII) && key.dropFirst().allSatisfy(\.isNumber)
        return keyNames.contains(key) || function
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
            } else if let image = (node as? NSImageView)?.image ?? (node as? NSCell)?.image,
                image.accessibilityDescription == label, image.withSymbolConfiguration(.init(pointSize: 12, weight: .regular)) != nil
            {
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

    /// The rules on a control's cell: the control's label and role reached it, a titled control reads its title, and
    /// a symbol-only control's tooltip starts with its label.
    mutating func inspectControl(_ node: any NSAccessibilityProtocol, role: NSAccessibility.Role, path: [String]) {
        guard let cell = node as? NSCell, let control = controls[ObjectIdentifier(cell)] else {
            return
        }
        let own = cell.accessibilityLabel() ?? ""
        if let given = control.accessibilityLabel(), !given.isEmpty, given != own {
            findings.append(.labelNotOnCell(path: path, label: given))
        }
        // A control answers the unknown role until one is set on it; then its cell must answer the same.
        if let given = control.accessibilityRole(), given != .unknown, given != role {
            findings.append(.roleNotOnCell(path: path, role: given.rawValue))
        }
        guard let button = control as? NSButton else {
            return
        }
        let title = Self.shownTitle(of: button)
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

    /// The words `button` shows, normalised: its title, or, for a button whose title is empty or not shown (an
    /// image-only one), the words it draws in the labels inside it (a pill's "Message" beside its glyph). A label inside
    /// it that is hidden from VoiceOver is part of its picture (a monogram's initials), not a title. A button that shows
    /// only its image and no words shows no title, whatever its title holds (AppKit's default "Button").
    static func shownTitle(of button: NSButton) -> String {
        // A visible caption can be a sibling, as on the rail. Check its words against the spoken name too.
        if let caption = button.accessibilityTitleUIElement() as? NSTextField, !caption.isHiddenOrHasHiddenAncestor {
            return AccessibilityAudit.normalised(caption.stringValue)
        }
        let title = button.imagePosition == .imageOnly ? "" : AccessibilityAudit.normalised(button.title)
        guard title.isEmpty else {
            return title
        }
        return AccessibilityAudit.normalised(drawnWords(in: button).joined(separator: " "))
    }

    /// The words the labels inside `view` show, in subview order: every label that shows and VoiceOver could read, not
    /// those of a control nested inside it, which shows its own.
    static func drawnWords(in view: NSView) -> [String] {
        view.subviews.flatMap { subview -> [String] in
            if subview.isHidden || subview.alphaValue == 0 {
                return []
            }
            if let label = subview as? NSTextField {
                let read = label.cell?.isAccessibilityElement() ?? label.isAccessibilityElement()
                return label.isEditable || !read ? [] : [label.stringValue]
            }
            return subview is NSControl ? [] : drawnWords(in: subview)
        }
    }

    /// Reports visible controls and table rows missed by the walk.
    /// SwiftUI builds its own tree separately.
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
                if subview is PinnedMessageCard, view.subviews.contains(where: { $0 is RowAccessibilityTarget && visited.contains(ObjectIdentifier($0)) }) {
                    continue
                }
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

    /// Message actions can be exposed by the row, its table cell, or the button on a pinned card.
    func isReached(_ view: NSView) -> Bool {
        if visited.contains(ObjectIdentifier(view)) {
            return true
        }
        if let cell = (view as? NSControl)?.cell, visited.contains(ObjectIdentifier(cell)) {
            return true
        }
        if let button = view as? NSButton, !button.isAccessibilityElement(), button.cell?.isAccessibilityElement() != true {
            return rowsWithActions.contains { button.isDescendant(of: $0) }
        }
        return false
    }
}
