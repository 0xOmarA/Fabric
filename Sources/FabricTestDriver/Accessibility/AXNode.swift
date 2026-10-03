internal import AppKit
internal import ApplicationServices

/// One element of another application's interface, read through the Accessibility API.
///
/// Reads never throw: an element that vanished or does not answer simply has no attribute, so searches skip it and the
/// command's deadline decides when to give up. Every read is one synchronous message bounded by the global messaging
/// timeout that `AccessibilityTrustCheck.configure()` sets.
struct AXNode {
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

    /// `AXValue` read as a switch or checkbox state (0 off, 1 on); nothing for other values.
    var switchState: SwitchState? {
        guard let number = AccessibilityCalls.copyAttribute("AXValue", of: element) as? NSNumber else {
            return nil
        }
        return number.intValue == 0 ? .off : .on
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

    /// Sets a boolean attribute.
    func setFlag(_ attribute: String, _ value: Bool) -> AXError {
        AXUIElementSetAttributeValue(element, attribute as CFString, (value ? kCFBooleanTrue : kCFBooleanFalse) as CFTypeRef)
    }

    /// Every descendant in breadth-first order, the element itself excluded, bounded so a huge tree (a long System
    /// Settings list) cannot stall a command.
    func descendants(maxDepth: Int = 12, limit: Int = 4000) -> [AXNode] {
        Array(
            sequence(first: children) { level in level.flatMap(\.children) }
                .lazy
                .prefix(maxDepth)
                .prefix { !$0.isEmpty }
                .joined()
                .prefix(limit))
    }

    /// The texts of this element and its descendants, in tree order, without duplicates.
    func allTexts(maxDepth: Int = 6) -> [String] {
        let texts = ([self] + descendants(maxDepth: maxDepth, limit: 400)).flatMap(\.ownTexts)
        return texts.reduce(into: [String]()) { unique, text in
            if !unique.contains(text) {
                unique.append(text)
            }
        }
    }

    /// Whether this element or a descendant shows `text` (compared by `TextMatch`).
    func shows(_ text: String) -> Bool {
        allTexts().contains { TextMatch.contains($0, text) }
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
