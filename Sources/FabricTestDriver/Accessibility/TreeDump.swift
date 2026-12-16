internal import AppKit
internal import FabricTestChannel

/// `dumpTree`: the Accessibility tree of one application, or around one point of the screen, as text, one element per
/// line, for finding the role, identifier and label of a control when macOS changes an interface the driver drives.
///
/// The preparation opens the surface first (a System Settings pane by URL, a menu-bar extra by pressing it) and is
/// undone after the dump (System Settings quit, the extra pressed again), so a dump leaves nothing open. No key is
/// posted: a key would go to whichever app has the person's focus.
/// Both preparations take the person's focus, so while the run asks for the built-in display (`SystemWindowGate`),
/// neither opens anything and the dump answers the gate's refusal.
enum TreeDump {
    /// Performs the preparation of `target`, dumps the application's tree and undoes the preparation.
    static func dump(_ target: TreeDumpTarget, deadline: Deadline) -> DriverResult {
        switch target.preparation {
        case .nothing:
            return lines(of: target, deadline: deadline)
        case .openURL(let pane):
            return SystemSettingsUI.withPane(pane, deadline: deadline) { _ in
                Deadline.spin(for: .seconds(2))
                return lines(of: target, deadline: deadline)
            }
        case .pressMenuExtra(let identifier):
            if let refusal = SystemWindowGate.process.refusal(opening: "the menu-bar extra \(identifier)") {
                return refusal
            }
            guard let extra = MenuExtras.item(identifier, within: deadline), extra.perform("AXPress") == .success else {
                return .failed(reason: "no menu-bar extra \(identifier) could be pressed")
            }
            Deadline.spin(for: .milliseconds(1500))
            let result = lines(of: target, deadline: deadline)
            _ = extra.perform("AXPress")
            return result
        }
    }

    /// The dump of the root `target` names.
    private static func lines(of target: TreeDumpTarget, deadline: Deadline) -> DriverResult {
        switch target.root {
        case .application(let bundleIdentifier):
            guard let application = AXNode.application(bundleIdentifier: bundleIdentifier) else {
                return .notFound(what: "a running application \(bundleIdentifier)")
            }
            let roots = [application] + [application.node("AXExtrasMenuBar")].compactMap { $0 } + application.windows
            return .tree(lines: roots.until(deadline).flatMap { root in
                let attributes = AccessibilityCalls.copyAttributeNames(of: root.element)
                return ["== \(describe(root)) attributes=\(attributes)"]
                    + depthFirst(below: root, depth: 1, maxDepth: target.maxDepth, deadline: deadline)
            })
        case .elementAt(let x, let y):
            guard let element = AccessibilityCalls.element(at: CGPoint(x: x, y: y)).map(AXNode.init) else {
                return .notFound(what: "an element at \(x), \(y)")
            }
            let chain = Array(sequence(first: element) { $0.parent }.prefix(16).reversed())
            let window = chain.first { $0.role == "AXWindow" } ?? element
            return .tree(
                lines: chain.map { "^^ \(describe($0))" } + ["== \(describe(window))"]
                    + depthFirst(below: window, depth: 1, maxDepth: target.maxDepth, deadline: deadline))
        }
    }

    /// The descendants of `node` in depth-first order, indented by level.
    private static func depthFirst(below node: AXNode, depth: Int, maxDepth: Int, deadline: Deadline) -> [String] {
        guard depth <= maxDepth, !deadline.hasPassed else {
            return []
        }
        return node.children.until(deadline).flatMap { child in
            [String(repeating: "  ", count: depth) + describe(child)]
                + depthFirst(below: child, depth: depth + 1, maxDepth: maxDepth, deadline: deadline)
        }
    }

    /// One element's role, subrole, identifier, texts, value and actions.
    private static func describe(_ node: AXNode) -> String {
        let value = AccessibilityCalls.copyAttribute("AXValue", of: node.element).map(valueText)
        let fields: [String?] = [
            node.role.map { role in node.subrole.map { "\(role)/\($0)" } ?? role },
            node.identifier.map { "id=\($0)" },
            node.title.map { "title=\"\($0)\"" },
            node.label.map { "desc=\"\($0)\"" },
            value.map { "value=\($0)" },
            node.string("AXHelp").map { "help=\"\($0)\"" },
            node.actions.isEmpty ? nil : "actions=\(node.actions.map(\.title))",
        ]
        return fields.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// An attribute value as short text.
    private static func valueText(_ value: CFTypeRef) -> String {
        switch value {
        case let text as String: "\"\(text.prefix(120))\""
        case let number as NSNumber: number.stringValue
        default: String(describing: CFCopyTypeIDDescription(CFGetTypeID(value)) as String)
        }
    }
}
