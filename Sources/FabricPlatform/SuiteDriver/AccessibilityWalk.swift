package import AppKit
internal import Foundation

/// The requests an assistive client's calls become inside the app: when VoiceOver or another client asks the app
/// for an attribute, whether it may set one, to set one, for the action names or to perform one, the system sends the
/// element exactly these messages, and AppKit answers them from the NSAccessibility protocol methods of the element
/// (`accessibilityRole()`, `accessibilityChildren()`, `accessibilityPerformPress()`, ...), leaving out ignored
/// children and turning a value the client sets into an edit. The acceptance driver's in-app backend sends the same
/// messages, so it sees what AppKit hands a client, never Fabric's views.
///
/// The declarations name selectors AppKit implements on every object; the driver sends them through dynamic dispatch
/// (`AnyObject` lookup), so no object adopts this protocol, and a message an object does not answer is not sent.
@objc
@MainActor
protocol AccessibilityClientRequests {
    /// `accessibilityAttributeValue:`: the value of `attribute`.
    @objc(accessibilityAttributeValue:)
    optional func clientValue(of attribute: String) -> Any?
    /// `accessibilityIsAttributeSettable:`: whether a client may set `attribute`.
    @objc(accessibilityIsAttributeSettable:)
    optional func clientMaySet(_ attribute: String) -> Bool
    /// `accessibilitySetValue:forAttribute:`: a client sets `attribute` to `value`.
    @objc(accessibilitySetValue:forAttribute:)
    optional func clientSet(_ value: Any?, of attribute: String)
    /// `accessibilityActionNames`: the actions a client may ask for.
    @objc(accessibilityActionNames)
    optional func clientActionNames() -> [String]
    /// `accessibilityPerformAction:`: a client asks for `action`.
    @objc(accessibilityPerformAction:)
    optional func clientPerform(_ action: String)
}

/// One accessibility element of the app as an assistive client reads it, through the requests the system sends the
/// app on the client's behalf (`AccessibilityClientRequests`). The acceptance driver's in-app backend
/// (`SuiteDriverCommands`) sees the app only through these.
@MainActor
package struct AccessibilityElement {
    /// The element.
    package let object: NSObject

    /// The element `object` is, when it is an Objective-C object.
    package init?(_ object: Any) {
        guard let element = object as? NSObject else {
            return nil
        }
        self.object = element
    }

    /// The element's NSAccessibility protocol side, when it adopts the protocol.
    var modern: (any NSAccessibilityProtocol)? { object as? any NSAccessibilityProtocol }

    /// The value of the attribute `name` as a client reads it: what the app configured through the NSAccessibility
    /// protocol (`accessibilityLabel()`, ...; a value set with `setAccessibilityLabel(_:)` is only there), and when
    /// that is empty, AppKit's answer to `accessibilityAttributeValue:`, which a cell or another element without the
    /// protocol gives.
    package func attribute(_ name: String) -> Any? {
        if let configured = configured(name) {
            return configured
        }
        return legacy(name)
    }

    /// AppKit's answer to `accessibilityAttributeValue:` for `name`.
    package func legacy(_ name: String) -> Any? {
        (object as AnyObject).clientValue?(of: name) ?? nil
    }

    /// What the element's NSAccessibility protocol methods give for `name`; nil when they give nothing or an empty
    /// text, or the attribute is one the protocol does not answer the way a client reads it.
    func configured(_ name: String) -> Any? {
        guard let modern else {
            return nil
        }
        let found: Any? =
            switch name {
            case "AXRole": modern.accessibilityRole()?.rawValue
            case "AXSubrole": modern.accessibilitySubrole()?.rawValue
            case "AXTitle": modern.accessibilityTitle()
            case "AXDescription": modern.accessibilityLabel()
            case "AXValue": modern.accessibilityValue()
            case "AXPlaceholderValue": modern.accessibilityPlaceholderValue()
            case "AXHelp": modern.accessibilityHelp()
            case "AXIdentifier": modern.accessibilityIdentifier()
            default: nil
            }
        if let text = found as? String, text.isEmpty {
            return nil
        }
        return found
    }

    /// The text of the attribute `name`: a string, a number's decimal form, or an attributed string's characters.
    package func text(_ name: String) -> String {
        Self.text(attribute(name))
    }

    /// Its role (`AXRole`), empty when it has none.
    package var role: String { text("AXRole") }
    /// Its subrole (`AXSubrole`).
    package var subrole: String { text("AXSubrole") }
    /// Its title (`AXTitle`).
    package var title: String { text("AXTitle") }
    /// Its description (`AXDescription`): the label the app configured, unless it only repeats the title (a client
    /// then reads the title alone), else AppKit's.
    package var label: String {
        if let configured = modern?.accessibilityLabel(), !configured.isEmpty, configured != title {
            return configured
        }
        return Self.text(legacy("AXDescription"))
    }
    /// Its value (`AXValue`) as text.
    package var value: String { text("AXValue") }
    /// Its placeholder (`AXPlaceholderValue`).
    package var placeholder: String { text("AXPlaceholderValue") }
    /// Its help text (`AXHelp`).
    package var help: String { text("AXHelp") }
    /// Its identifier (`AXIdentifier`): the configured one, or the user-interface identifier of a view, window or
    /// menu item, which AppKit gives a client.
    package var identifier: String {
        let given = text("AXIdentifier")
        guard given.isEmpty, let item = object as? any NSUserInterfaceItemIdentification else {
            return given
        }
        return item.identifier?.rawValue ?? ""
    }
    /// Whether it is enabled (`AXEnabled`): AppKit's answer; an element that does not say is enabled, as the outside
    /// driver reads it.
    package var enabled: Bool { Self.text(legacy("AXEnabled")) != "0" }
    /// Whether it has the keyboard focus (`AXFocused`).
    package var focused: Bool { Self.text(legacy("AXFocused")) == "1" }

    /// The texts a query's `label` matches: title, description, value, placeholder, help and identifier.
    package var labels: [String] { [title, label, value, placeholder, help, identifier].filter { !$0.isEmpty } }

    /// Its children as a client gets them. A table, outline or list gives all its rows (`accessibilityRows()`, or
    /// AppKit's `AXRows`), loaded or on screen, as the outside driver walks them; any other element gives
    /// `ownChildren`.
    package var children: [AccessibilityElement] {
        if Self.collections.contains(role) {
            let rows = Self.unignored(modern?.accessibilityRows())
            let all = rows.isEmpty ? Self.elements(legacy("AXRows")).filter { !$0.role.isEmpty } : rows
            if !all.isEmpty {
                return all
            }
        }
        return ownChildren
    }

    /// Its children other than rows: the protocol's `accessibilityChildren()` with each child that is not an
    /// accessibility element replaced by its own (as `NSAccessibilityUnignoredChildren` does), or, when that gives none,
    /// AppKit's answer to the `AXChildren` request a client sends, which is the only place a SwiftUI hosting view lists
    /// its content.
    var ownChildren: [AccessibilityElement] {
        let found = Self.unignored(modern?.accessibilityChildren())
        guard found.isEmpty else {
            return found
        }
        return Self.elements(legacy("AXChildren")).filter { !$0.role.isEmpty }
    }

    /// The elements a client gets for `children`: each accessibility element, and in place of one that is not, its
    /// own children, read by the same rule.
    static func unignored(_ children: [Any]?) -> [AccessibilityElement] {
        (children ?? []).flatMap { child -> [AccessibilityElement] in
            guard let element = AccessibilityElement(child) else {
                return []
            }
            guard let modern = element.modern, !modern.isAccessibilityElement() else {
                return element.role.isEmpty ? [] : [element]
            }
            return element.ownChildren
        }
    }

    /// Its parent as a client gets it: the nearest ancestor that is an accessibility element.
    package var parent: AccessibilityElement? {
        var current = modern.flatMap { $0.accessibilityParent() } ?? legacy("AXParent")
        while let found = current.flatMap({ AccessibilityElement($0) }) {
            guard let modern = found.modern, !modern.isAccessibilityElement() else {
                return found
            }
            current = modern.accessibilityParent()
        }
        return nil
    }

    /// The names of the actions it performs, as `AXUIElementCopyActionNames` lists them to a client: AppKit's
    /// standard actions of the element, then its custom actions.
    package var actions: [String] {
        var standard = (object as AnyObject).clientActionNames?() ?? []
        if standard.isEmpty, object is any NSAccessibilityButton || Self.pressable.contains(role) {
            standard = ["AXPress"]
        }
        let custom = customActions.map { Self.customName($0.name) }.filter { !standard.contains($0) }
        return standard + custom
    }

    /// The custom actions the app gave it.
    var customActions: [NSAccessibilityCustomAction] {
        modern?.accessibilityCustomActions() ?? []
    }

    /// The action name a client sees for the custom action `name`.
    static func customName(_ name: String) -> String {
        "Name:\(name)\nTarget:0x0\nSelector:(null)"
    }

    /// Whether a client may set its value (`AXUIElementIsAttributeSettable` of `AXValue`).
    package var valueSettable: Bool {
        maySet("AXValue")
    }

    /// Whether a client may set the attribute `name`.
    package func maySet(_ name: String) -> Bool {
        (object as AnyObject).clientMaySet?(name) ?? false
    }

    /// Asks it for the action `name` (a standard action such as `AXPress` or a custom action's entry of `actions`);
    /// false when it does not list the action.
    package func perform(_ name: String) -> Bool {
        guard actions.contains(name) else {
            return false
        }
        if let custom = customActions.first(where: { Self.customName($0.name) == name || $0.name == name }), let handler = custom.handler {
            return handler()
        }
        if name == "AXPress", let modern, !((object as AnyObject).clientActionNames?() ?? []).contains(name) {
            return modern.accessibilityPerformPress()
        }
        guard let perform = (object as AnyObject).clientPerform else {
            return false
        }
        perform(name)
        return true
    }

    /// Sets the attribute `name` to `value` as a client does; false when a client may not set it.
    package func set(_ name: String, to value: Any) -> Bool {
        guard maySet(name), let set = (object as AnyObject).clientSet else {
            return false
        }
        set(value, name)
        return true
    }

    /// Whether this is the same element as `other`.
    package func same(as other: AccessibilityElement) -> Bool {
        object === other.object || object.isEqual(other.object)
    }

    /// The roles a client presses, whose elements list `AXPress` when AppKit lists no action.
    static let pressable: Set<String> = ["AXButton", "AXMenuButton", "AXPopUpButton", "AXRadioButton", "AXCheckBox"]

    /// The roles whose elements give their rows when they have no children.
    static let collections: Set<String> = ["AXTable", "AXOutline", "AXList"]

    /// The elements of an attribute value that holds a list of them.
    static func elements(_ value: Any?) -> [AccessibilityElement] {
        ((value as? [Any]) ?? []).compactMap { AccessibilityElement($0) }
    }

    /// The text of an attribute value as an outside client reads it.
    static func text(_ value: Any?) -> String {
        switch value {
        case let string as String: string
        case let number as NSNumber: number.stringValue
        case let attributed as NSAttributedString: attributed.string
        default: ""
        }
    }
}
