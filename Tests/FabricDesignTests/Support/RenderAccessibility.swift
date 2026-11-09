import AppKit
import FabricTestHarness
import FabricUI
import Foundation

/// DESIGN.md 5.5 `AccessibilityAudit` over a render's live window, run by the renderer at the moment of the render: ES's
/// in-process audit (FabricUI's `AccessibilityAudit`: every interactive element has a role and a label, every custom
/// action a name), extended with 5.5's window rules that need the live tree: every symbol-only control has a tooltip
/// (`everyControlHasALabelAndTooltip`), and the field is not exposed (`fieldAndGuttersAreNotExposed`; the gutters are
/// the field's own drawing). The surface rules of 5.5 (row labels of C34, message labels of C40, the hover bar's
/// actions) are the surface packages' checks over the same findings source.
@MainActor
enum RenderAccessibility {
    /// The findings of `window`'s tree from its frame view down, so the toolbar's items are audited with the content.
    static func findings(of window: NSWindow, render: RenderKey) -> [DesignFinding] {
        guard let root = FrameView.of(window) else {
            return [DesignFinding(audit: .accessibility, render: render, view: nil, problem: .accessibility("the window has no content view"))]
        }
        let report = FabricUI.AccessibilityAudit.audit(root)
        var problems = report.findings.filter { !isSystemWidget($0) }.map(Self.text)
        problems += untippedSymbolButtons(under: root).map { button in
            "symbol-only AXButton \"\(button.accessibilityLabel() ?? "")\" has no tooltip"
        }
        problems += exposedFields(under: root).map { "the field \(NSStringFromClass(type(of: $0))) is exposed to accessibility" }
        return problems.map { DesignFinding(audit: .accessibility, render: render, view: nil, problem: .accessibility($0)) }
    }

    /// The type-name prefix of the window's traffic lights and their cells: the system's own widgets, which it labels
    /// on screen (offscreen they answer no label), so they are not Fabric's controls to judge.
    static let systemWidgetPrefix = "_NSTheme"

    /// Whether `finding` is about one of the window's traffic lights.
    static func isSystemWidget(_ finding: AuditFinding) -> Bool {
        (finding.path.last ?? "").hasPrefix(systemWidgetPrefix)
    }

    /// Whether `button` shows a symbol and no title.
    static func isSymbolOnly(_ button: NSButton) -> Bool {
        button.image != nil && (button.imagePosition == .imageOnly || button.title.isEmpty)
    }

    /// The visible symbol-only buttons under `root` with no tooltip, the window's traffic lights aside.
    static func untippedSymbolButtons(under root: NSView) -> [NSButton] {
        var found: [NSButton] = []
        var pending = [root]
        while let view = pending.popLast() {
            if let button = view as? NSButton, !NSStringFromClass(type(of: button)).hasPrefix(systemWidgetPrefix), !button.isHiddenOrHasHiddenAncestor,
                isSymbolOnly(button), (button.toolTip ?? "").isEmpty
            {
                found.append(button)
            }
            pending += view.subviews
        }
        return found
    }

    /// The field views under `root` that are accessibility elements.
    static func exposedFields(under root: NSView) -> [NSView] {
        var found: [NSView] = []
        var pending = [root]
        while let view = pending.popLast() {
            if view is FieldView, !view.isHiddenOrHasHiddenAncestor, view.isAccessibilityElement() {
                found.append(view)
            }
            pending += view.subviews
        }
        return found
    }

    /// One finding of ES's audit as text.
    static func text(_ finding: AuditFinding) -> String {
        switch finding {
        case .noRoot: "the window has no view to audit"
        case .missingRole(let path): "an interactive element has no role at \(path.joined(separator: " > "))"
        case .missingLabel(let path, let role): "\(role) has no label at \(path.joined(separator: " > "))"
        case .unnamedAction(let path): "a custom action has no name at \(path.joined(separator: " > "))"
        case .labelNotOnCell(let path, let label): "the label \"\(label)\" is on the control, not on the cell VoiceOver reads, at \(path.joined(separator: " > "))"
        case .labelIsNotTitle(let path, let label, let title): "a control titled \"\(title)\" reads \"\(label)\" at \(path.joined(separator: " > "))"
        case .tooltipDoesNotStartWithLabel(let path, let label, let tooltip):
            "the tooltip \"\(tooltip)\" of a symbol-only control does not start with its label \"\(label)\" at \(path.joined(separator: " > "))"
        case .unknownRole(let path): "an element has no role at \(path.joined(separator: " > "))"
        case .unnamedImage(let path): "an image has no name at \(path.joined(separator: " > "))"
        case .symbolName(let path, let label): "an element reads the symbol's words \"\(label)\" at \(path.joined(separator: " > "))"
        case .looseRadioButton(let path, let label): "the radio button \"\(label)\" is not in a named group at \(path.joined(separator: " > "))"
        case .unnamedList(let path, let role): "\(role) has no name at \(path.joined(separator: " > "))"
        case .unreachable(let path): "a control that shows is not reachable at \(path.joined(separator: " > "))"
        case .keyInLabel(let path, let label): "the control reads its key in \"\(label)\" at \(path.joined(separator: " > "))"
        }
    }
}
