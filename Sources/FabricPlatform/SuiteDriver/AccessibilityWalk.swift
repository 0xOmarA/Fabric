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

    /// The value of the attribute `name`.
    package func attribute(_ name: String) -> Any? {
        (object as AnyObject).clientValue?(of: name) ?? nil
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
    /// Its description (`AXDescription`).
    package var label: String { text("AXDescription") }
    /// Its value (`AXValue`) as text.
    package var value: String { text("AXValue") }
    /// Its placeholder (`AXPlaceholderValue`).
    package var placeholder: String { text("AXPlaceholderValue") }
    /// Its help text (`AXHelp`).
    package var help: String { text("AXHelp") }
    /// Its identifier (`AXIdentifier`).
    package var identifier: String { text("AXIdentifier") }
    /// Whether it is enabled (`AXEnabled`); an element that does not say is enabled, as the outside driver reads it.
    package var enabled: Bool { text("AXEnabled") != "0" }
    /// Whether it has the keyboard focus (`AXFocused`).
    package var focused: Bool { text("AXFocused") == "1" }

    /// The texts a query's `label` matches: title, description, value, placeholder, help and identifier.
    package var labels: [String] { [title, label, value, placeholder, help, identifier].filter { !$0.isEmpty } }

    /// Its children (`AXChildren`); a table, outline or list without children gives its rows (`AXRows`).
    package var children: [AccessibilityElement] {
        var found = Self.elements(attribute("AXChildren"))
        if found.isEmpty, Self.collections.contains(role) {
            found = Self.elements(attribute("AXRows"))
        }
        return found
    }

    /// Its parent (`AXParent`).
    package var parent: AccessibilityElement? {
        attribute("AXParent").flatMap { AccessibilityElement($0) }
    }

    /// The names of the actions it performs, as `AXUIElementCopyActionNames` lists them to a client.
    package var actions: [String] {
        (object as AnyObject).clientActionNames?() ?? []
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
        guard actions.contains(name), let perform = (object as AnyObject).clientPerform else {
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
