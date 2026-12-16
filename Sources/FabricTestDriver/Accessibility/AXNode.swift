internal import AppKit
internal import ApplicationServices
internal import FabricTestChannel

/// One element of another application's interface, read through the Accessibility API.
///
/// Reads never throw: an element that vanished or does not answer simply has no attribute, so searches skip it and the
/// command's deadline decides when to give up. Every read is one synchronous message bounded by the global messaging
/// timeout that `AccessibilityTrustCheck.configure()` sets, and every tree walk, and every search over one, stops at
/// the command's deadline (`TreeWalk`), so an unresponsive application keeps a command past its deadline by at most the
/// reads one element's search predicate makes, each bounded by that timeout.
struct AXNode: TreeNode {
    /// The element.
    let element: AXUIElement

    /// The application element of `pid`.
    static func application(_ pid: Int32) -> AXNode {
        AXNode(element: AXUIElementCreateApplication(pid))
    }

    /// The application element of the first running process of `bundleIdentifier`.
    static func application(bundleIdentifier: String) -> AXNode? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first.map {
            application($0.processIdentifier)
        }
    }

    /// A string attribute.
    func string(_ attribute: String) -> String? {
        AccessibilityCalls.copyAttribute(attribute, of: element) as? String
    }

    /// A child element attribute.
    func node(_ attribute: String) -> AXNode? {
        AccessibilityCalls.copyAttribute(attribute, of: element).flatMap(AccessibilityCalls.element(from:)).map {
            AXNode(element: $0)
        }
    }

    /// An element-array attribute; empty when absent.
    func nodes(_ attribute: String) -> [AXNode] {
        ((AccessibilityCalls.copyAttribute(attribute, of: element) as? [AXUIElement]) ?? []).map {
            AXNode(element: $0)
        }
    }

    /// `AXRole`.
    var role: String? { string("AXRole") }
    /// `AXSubrole`.
    var subrole: String? { string("AXSubrole") }
    /// `AXTitle`.
    var title: String? { string("AXTitle") }
    /// `AXDescription`.
    var label: String? { string("AXDescription") }
    /// `AXIdentifier`.
    var identifier: String? { string("AXIdentifier") }
    /// `AXChildren`.
    var children: [AXNode] { nodes("AXChildren") }
    /// `AXWindows` of an application element.
    var windows: [AXNode] { nodes("AXWindows") }
    /// `AXParent`.
    var parent: AXNode? { node("AXParent") }

    /// `AXValue` when it is text.
    var textValue: String? { string("AXValue") }

    /// `AXValue` read as a switch or checkbox state (0 off, 1 on); nothing for other values, including a mixed checkbox
    /// (2), so a state that is neither is never pressed as if it were known.
    var switchState: SwitchState? {
        guard let number = AccessibilityCalls.copyAttribute("AXValue", of: element) as? NSNumber else {
            return nil
        }
        return switch number.intValue {
        case 0: .off
        case 1: .on
        default: nil
        }
    }

    /// A numeric attribute (a slider's `AXValue`, `AXMinValue`, `AXMaxValue`); nothing when absent or not a number.
    func number(_ attribute: String) -> Double? {
        (AccessibilityCalls.copyAttribute(attribute, of: element) as? NSNumber)?.doubleValue
    }

    /// A boolean attribute; nothing when absent or not a number.
    func flag(_ attribute: String) -> Bool? {
        (AccessibilityCalls.copyAttribute(attribute, of: element) as? NSNumber)?.boolValue
    }

    /// `AXURL` as a file path, which Dock items carry.
    var filePath: String? {
        (AccessibilityCalls.copyAttribute("AXURL", of: element) as? URL)?.standardizedFileURL.path(percentEncoded: false)
    }

    /// The texts this element itself shows or announces, without empty ones.
    var ownTexts: [String] {
        [title, label, textValue, string("AXHelp")].compactMap { $0 }.filter { !$0.isEmpty }
    }

    /// The raw action names, custom actions included.
    var actionNames: [String] {
        AccessibilityCalls.copyActionNames(of: element)
    }

    /// The actions by their displayed name: `Name:Reply\nTarget:…` becomes `Reply`, standard actions keep their `AX…`
    /// name.
    var actions: [NamedAction] {
        actionNames.map { raw in
            let firstLine = raw.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? raw
            let title = firstLine.hasPrefix("Name:") ? String(firstLine.dropFirst("Name:".count)) : firstLine
            return NamedAction(raw: raw, title: title)
        }
    }

    /// Performs an action by its raw name.
    func perform(_ action: String) -> AXError {
        AXUIElementPerformAction(element, action as CFString)
    }

    /// Sets a text attribute (a text field's `AXValue`, `AXFocused` through `setFlag`).
    func set(_ attribute: String, text: String) -> AXError {
        AXUIElementSetAttributeValue(element, attribute as CFString, text as CFString)
    }

    /// Sets a numeric attribute (a slider's `AXValue`).
    func setNumber(_ attribute: String, _ number: Double) -> AXError {
        AXUIElementSetAttributeValue(element, attribute as CFString, NSNumber(value: number))
    }

    /// Sets a boolean attribute.
    func setFlag(_ attribute: String, _ value: Bool) -> AXError {
        AXUIElementSetAttributeValue(element, attribute as CFString, (value ? kCFBooleanTrue : kCFBooleanFalse) as CFTypeRef)
    }

    /// Every descendant in breadth-first order, the element itself excluded, as a lazy `TreeWalk` bounded so a huge
    /// tree (a long System Settings list) cannot stall a command: by depth, by count, and by `deadline`, which is
    /// checked before every read of children and before every element is handed out. A search over the walk itself
    /// therefore stops reading at the deadline, predicate included; an array copied out of it would not, so callers
    /// search the walk directly.
    func descendants(maxDepth: Int = 12, limit: Int = 4000, within deadline: Deadline) -> TreeWalk<AXNode> {
        TreeWalk(root: self, rootInclusion: .excluded, maxDepth: maxDepth, limit: limit, deadline: deadline)
    }
}

/// `AXNode` shows texts: its title, label, value and help (`ownTexts`).
extension AXNode: TextNode {}

/// The searches over the texts of an element and its descendants. `AXNode` is the one conformance the driver uses; the
/// protocol lets the texts' order and their duplicates be tested over a tree a test builds.
extension TextNode {
    /// The texts of this element and its descendants, in tree order, without duplicates; read only while `deadline` has
    /// not passed, this element's own texts included.
    func allTexts(maxDepth: Int = 6, within deadline: Deadline) -> [String] {
        TreeWalk(root: self, rootInclusion: .included, maxDepth: maxDepth, limit: 400, deadline: deadline)
            .flatMap(\.ownTexts)
            .reduce(into: [String]()) { unique, text in
                if !unique.contains(text) {
                    unique.append(text)
                }
            }
    }

    /// Whether this element or a descendant shows `text` (compared by `TextMatch`).
    func shows(_ text: String, within deadline: Deadline) -> Bool {
        allTexts(within: deadline).contains { TextMatch.contains($0, text) }
    }
}

/// Elements compare by the interface element they name (`CFEqual`), so a window read twice is recognised as the same.
extension AXNode: Equatable {
    /// Whether both name the same interface element.
    static func == (lhs: AXNode, rhs: AXNode) -> Bool {
        CFEqual(lhs.element, rhs.element)
    }
}

/// An action of an element by its displayed name.
struct NamedAction: Equatable {
    /// The name to pass to `AXUIElementPerformAction`.
    let raw: String
    /// The displayed title (`Reply`, `Mark as Read`, `AXPress`).
    let title: String
}

/// Text comparison for interface labels: case-insensitive, with typographic apostrophes and non-breaking spaces folded,
/// because macOS writes "Don’t Allow" with U+2019.
enum TextMatch {
    /// Whether `text` contains `fragment`.
    static func contains(_ text: String, _ fragment: String) -> Bool {
        fold(text).contains(fold(fragment))
    }

    /// Whether `text` starts with `prefix`.
    static func hasPrefix(_ text: String, _ prefix: String) -> Bool {
        fold(text).hasPrefix(fold(prefix))
    }

    /// Whether `text` equals `other`.
    static func equals(_ text: String, _ other: String) -> Bool {
        fold(text) == fold(other)
    }

    /// The comparison form of a label.
    private static func fold(_ text: String) -> String {
        text.replacing("\u{2019}", with: "'").replacing("\u{00A0}", with: " ").lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
