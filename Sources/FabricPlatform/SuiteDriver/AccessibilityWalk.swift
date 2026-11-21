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
    optional func clientActionNames() -> Any?
    /// `accessibilityPerformAction:`: a client asks for `action`.
    @objc(accessibilityPerformAction:)
    optional func clientPerform(_ action: String)
}

/// The NSAccessibility methods an element implements, sent by selector: AppKit calls these when a client asks, and an
/// element answers through them whether or not it declares the protocol to Swift (SwiftUI's content nodes, for one,
/// implement them and declare nothing, and answer none of the requests of `AccessibilityClientRequests`). The driver
/// sends them through dynamic dispatch, so a method an element does not implement is not sent.
///
/// Every method that answers with an object is declared to return `Any?`, never `String?` or `[Any]?`: an element may
/// answer with an object of another kind (a number, an attributed string, an array where a string belongs), and Swift's
/// bridge of such an answer to a declared `String` raises an Objective-C exception that ends the app (row B21's test
/// copy, 2026-11-17). The reader then takes what it can read (`AccessibilityElement.text`, `elements`) and treats
/// anything else as absent.
@objc
@MainActor
protocol AccessibilityMethods {
    /// `accessibilityRole`.
    @objc(accessibilityRole) optional func axRole() -> Any?
    /// `accessibilitySubrole`.
    @objc(accessibilitySubrole) optional func axSubrole() -> Any?
    /// `accessibilityTitle`.
    @objc(accessibilityTitle) optional func axTitle() -> Any?
    /// `accessibilityLabel`, which a client reads as the description.
    @objc(accessibilityLabel) optional func axLabel() -> Any?
    /// `accessibilityValue`.
    @objc(accessibilityValue) optional func axValue() -> Any?
    /// `accessibilityPlaceholderValue`.
    @objc(accessibilityPlaceholderValue) optional func axPlaceholder() -> Any?
    /// `accessibilityHelp`.
    @objc(accessibilityHelp) optional func axHelp() -> Any?
    /// `accessibilityIdentifier`.
    @objc(accessibilityIdentifier) optional func axIdentifier() -> Any?
    /// `accessibilityChildren`.
    @objc(accessibilityChildren) optional func axChildren() -> Any?
    /// `accessibilityRows`.
    @objc(accessibilityRows) optional func axRows() -> Any?
    /// `accessibilityParent`.
    @objc(accessibilityParent) optional func axParent() -> Any?
    /// `isAccessibilityElement`.
    @objc(isAccessibilityElement) optional func axIsElement() -> Bool
    /// `isAccessibilityEnabled`.
    @objc(isAccessibilityEnabled) optional func axIsEnabled() -> Bool
    /// `isAccessibilitySelected`.
    @objc(isAccessibilitySelected) optional func axIsSelected() -> Bool
    /// `accessibilityCustomActions`.
    @objc(accessibilityCustomActions) optional func axCustomActions() -> Any?
    /// `accessibilityFrame`, in screen coordinates.
    @objc(accessibilityFrame) optional func axFrame() -> NSRect
    /// `isAccessibilitySelectorAllowed:`, which AppKit asks before it lists or performs an action.
    @objc(isAccessibilitySelectorAllowed:) optional func axAllows(_ selector: Selector) -> Bool
    /// `accessibilityPerformPress`.
    @objc(accessibilityPerformPress) optional func axPress() -> Bool
    /// `accessibilityPerformShowMenu`.
    @objc(accessibilityPerformShowMenu) optional func axShowMenu() -> Bool
    /// `accessibilityPerformIncrement`.
    @objc(accessibilityPerformIncrement) optional func axIncrement() -> Bool
    /// `accessibilityPerformDecrement`.
    @objc(accessibilityPerformDecrement) optional func axDecrement() -> Bool
    /// `accessibilityPerformConfirm`.
    @objc(accessibilityPerformConfirm) optional func axConfirm() -> Bool
    /// `accessibilityPerformCancel`.
    @objc(accessibilityPerformCancel) optional func axCancel() -> Bool
    /// `accessibilityPerformPick`.
    @objc(accessibilityPerformPick) optional func axPick() -> Bool
}

/// One accessibility element of the app as an assistive client reads it: through the NSAccessibility methods it
/// implements (`AccessibilityMethods`), and through the requests the system sends the app on a client's behalf
/// (`AccessibilityClientRequests`), which AppKit answers for its views and cells. The acceptance driver's in-app
/// backend (`SuiteDriverCommands`) sees the app only through these.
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

    /// The element, for sending it messages by selector.
    private var sent: AnyObject { object }

    /// The value of the attribute `name` as a client reads it: what the element's NSAccessibility methods give (a
    /// value the app set with `setAccessibilityLabel(_:)` and the like is only there), and when that is empty,
    /// AppKit's answer to `accessibilityAttributeValue:`, which a cell gives.
    package func attribute(_ name: String) -> Any? {
        if let configured = configured(name) {
            return configured
        }
        return legacy(name)
    }

    /// AppKit's answer to `accessibilityAttributeValue:` for `name`.
    package func legacy(_ name: String) -> Any? {
        sent.clientValue?(of: name) ?? nil
    }

    /// What the element's NSAccessibility methods give for `name`; nil when they give nothing or an empty text, or the
    /// attribute is one they do not answer the way a client reads it.
    func configured(_ name: String) -> Any? {
        let found: Any? =
            switch name {
            case "AXRole": sent.axRole?() ?? nil
            case "AXSubrole": sent.axSubrole?() ?? nil
            case "AXTitle": sent.axTitle?() ?? nil
            case "AXDescription": sent.axLabel?() ?? nil
            case "AXValue": sent.axValue?() ?? nil
            case "AXPlaceholderValue": sent.axPlaceholder?() ?? nil
            case "AXHelp": sent.axHelp?() ?? nil
            case "AXIdentifier": sent.axIdentifier?() ?? nil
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
        let configured = Self.text(sent.axLabel?() ?? nil)
        if !configured.isEmpty, configured != title {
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
    /// Whether it is enabled (`AXEnabled`): AppKit's answer for a view or cell, and a pure accessibility element's own
    /// `isAccessibilityEnabled`, which is what a client reads from one; an element that says neither is enabled, as
    /// the outside driver reads it.
    package var enabled: Bool {
        let given = Self.text(legacy("AXEnabled"))
        guard given.isEmpty, Self.isPureElement(object), let own = sent.axIsEnabled?() else {
            return given != "0"
        }
        return own
    }
    /// Whether it has the keyboard focus (`AXFocused`).
    package var focused: Bool { Self.text(legacy("AXFocused")) == "1" }
    /// Whether this row or cell is selected (`AXSelected`).
    package var selected: Bool {
        if let selected = legacy("AXSelected") as? NSNumber { return selected.boolValue }
        return sent.axIsSelected?() ?? false
    }
    /// Its frame in screen coordinates (`accessibilityFrame`), nil when it gives none.
    package var frame: NSRect? { sent.axFrame?() }

    /// The texts a query's `label` matches: title, description, value, placeholder, help and identifier.
    package var labels: [String] { [title, label, value, placeholder, help, identifier].filter { !$0.isEmpty } }

    /// Whether it says it is an accessibility element (`isAccessibilityElement`); an element that does not say is one.
    var isElement: Bool { sent.axIsElement?() ?? true }

    /// Its children as a client gets them. A table, outline or list gives AppKit's answer to `AXChildren`, which holds
    /// every loaded row and its columns, not only the rows on screen that `accessibilityChildren()` gives; when that
    /// holds no row, its rows (none for an empty table, whose column a client is not given). Any other element gives
    /// `ownChildren`.
    package var children: [AccessibilityElement] {
        if Self.collections.contains(role) {
            let answered = Self.elements(legacy("AXChildren")).filter { !$0.role.isEmpty }
            if answered.contains(where: { $0.role != "AXColumn" }) {
                return answered
            }
            let rows = Self.unignored((sent.axRows?() ?? nil) as? [Any])
            let all = rows.isEmpty ? Self.elements(legacy("AXRows")).filter { !$0.role.isEmpty } : rows
            if !all.isEmpty || !answered.isEmpty {
                return all
            }
        }
        return ownChildren
    }

    /// Its children other than a collection's: `accessibilityChildren()` with each child that is not an accessibility
    /// element replaced by its own (as `NSAccessibilityUnignoredChildren` does), or, when that gives none, AppKit's
    /// answer to the `AXChildren` request a client sends.
    var ownChildren: [AccessibilityElement] {
        let found = Self.unignored((sent.axChildren?() ?? nil) as? [Any])
        guard found.isEmpty else {
            return found
        }
        return Self.elements(legacy("AXChildren")).filter { !$0.role.isEmpty }
    }

    /// What `accessibilityChildren()` alone gives, with no fallback: the list a SwiftUI hosting view leaves empty until
    /// SwiftUI has built its tree.
    package var declaredChildren: [Any] {
        ((sent.axChildren?() ?? nil) as? [Any]) ?? []
    }

    /// The elements a client gets for `children`: each accessibility element with a role, and in place of one that is
    /// not an element, its own children, read by the same rule.
    static func unignored(_ children: [Any]?) -> [AccessibilityElement] {
        (children ?? []).flatMap { child -> [AccessibilityElement] in
            guard let element = AccessibilityElement(child) else {
                return []
            }
            guard element.isElement else {
                return element.ownChildren
            }
            return element.role.isEmpty ? [] : [element]
        }
    }

    /// The element `accessibilityParent` names, or AppKit's `AXParent`.
    package var rawParent: AccessibilityElement? {
        (sent.axParent?() ?? nil).flatMap { AccessibilityElement($0) } ?? legacy("AXParent").flatMap { AccessibilityElement($0) }
    }

    /// Its parent as a client gets it: the nearest ancestor that is an accessibility element.
    package var parent: AccessibilityElement? {
        var current = rawParent
        while let found = current {
            guard !found.isElement else {
                return found
            }
            current = found.rawParent
        }
        return nil
    }

    /// The names of the actions it performs, as `AXUIElementCopyActionNames` lists them to a client: AppKit's
    /// standard actions of a view or cell, or the standard actions a pure accessibility element implements and allows
    /// (`isAccessibilitySelectorAllowed:`; a SwiftUI node, which AppKit's list does not describe), then its custom
    /// actions. A view whose class overrides a perform method, and an `NSAccessibilityElement` subclass, which allows
    /// every selector by default, are listed with what their class implements to an outside client, which nothing in
    /// process can tell without comparing method implementations; such an element lists `AXPress` here only for a
    /// pressable role, and is pressed all the same (`perform`).
    package var actions: [String] {
        var standard = Self.strings(sent.clientActionNames?() ?? nil)
        if standard.isEmpty, Self.isPureElement(object), !(object is NSAccessibilityElement) {
            standard = Self.performers.filter { performer in
                let selector = NSSelectorFromString(performer.selector)
                return object.responds(to: selector) && sent.axAllows?(selector) != false
            }.map(\.name)
        } else if standard.isEmpty, object is any NSAccessibilityButton || Self.pressable.contains(role) {
            standard = ["AXPress"]
        }
        let custom = customActions.map { Self.customName($0.name) }.filter { !standard.contains($0) }
        return standard + custom
    }

    /// The custom actions the app gave it.
    var customActions: [NSAccessibilityCustomAction] {
        ((sent.axCustomActions?() ?? nil) as? [Any] ?? []).compactMap { $0 as? NSAccessibilityCustomAction }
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
        sent.clientMaySet?(name) ?? false
    }

    /// Asks it for the action `name` (a standard action such as `AXPress`, or a custom action's entry of `actions`):
    /// a standard action AppKit does not list goes to the element's own perform method, which answers false when the
    /// element does not do it, as a client's request would; false too for an action it neither lists nor implements.
    package func perform(_ name: String) -> Bool {
        let standard = Self.performers.contains { $0.name == name }
        guard actions.contains(name) || standard else {
            return false
        }
        if let custom = customActions.first(where: { Self.customName($0.name) == name || $0.name == name }), let handler = custom.handler {
            return handler()
        }
        if !Self.strings(sent.clientActionNames?() ?? nil).contains(name), let performed = performDirectly(name) {
            return performed
        }
        guard let perform = sent.clientPerform else {
            return false
        }
        perform(name)
        return true
    }

    /// Performs the standard action `name` through the element's own perform method, nil when it has none.
    func performDirectly(_ name: String) -> Bool? {
        switch name {
        case "AXPress": sent.axPress?()
        case "AXShowMenu": sent.axShowMenu?()
        case "AXIncrement": sent.axIncrement?()
        case "AXDecrement": sent.axDecrement?()
        case "AXConfirm": sent.axConfirm?()
        case "AXCancel": sent.axCancel?()
        case "AXPick": sent.axPick?()
        default: nil
        }
    }

    /// Sets the attribute `name` to `value` as a client does; false when a client may not set it.
    package func set(_ name: String, to value: Any) -> Bool {
        guard maySet(name), let set = sent.clientSet else {
            return false
        }
        set(value, name)
        return true
    }

    /// Whether this is the same element as `other`.
    package func same(as other: AccessibilityElement) -> Bool {
        object === other.object || object.isEqual(other.object)
    }

    /// Whether `object` is an accessibility element of its own rather than a view, a cell or a window, whose actions
    /// AppKit lists.
    static func isPureElement(_ object: NSObject) -> Bool {
        !(object is NSView || object is NSCell || object is NSWindow || object is NSApplication)
    }

    /// The standard actions by the perform method that does each.
    static let performers: [(name: String, selector: String)] = [
        ("AXPress", "accessibilityPerformPress"), ("AXShowMenu", "accessibilityPerformShowMenu"),
        ("AXIncrement", "accessibilityPerformIncrement"), ("AXDecrement", "accessibilityPerformDecrement"),
        ("AXConfirm", "accessibilityPerformConfirm"), ("AXCancel", "accessibilityPerformCancel"), ("AXPick", "accessibilityPerformPick"),
    ]

    /// The roles a client presses, whose elements list `AXPress` when AppKit lists no action.
    static let pressable: Set<String> = ["AXButton", "AXMenuButton", "AXPopUpButton", "AXRadioButton", "AXCheckBox"]

    /// The roles whose elements are collections of rows.
    static let collections: Set<String> = ["AXTable", "AXOutline", "AXList"]

    /// The elements of an attribute value that holds a list of them.
    static func elements(_ value: Any?) -> [AccessibilityElement] {
        ((value as? [Any]) ?? []).compactMap { AccessibilityElement($0) }
    }

    /// The strings of an answer that should be a list of them; an answer of another kind, or an item that is no string,
    /// is left out.
    static func strings(_ value: Any?) -> [String] {
        ((value as? [Any]) ?? []).compactMap { $0 as? String }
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
