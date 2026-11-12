package import AppKit
internal import Foundation

/// One accessibility element of the app, read through the NSAccessibility methods macOS calls on the app's behalf when
/// VoiceOver or another assistive client asks (`accessibilityRole`, `accessibilityChildren`, ...). The acceptance
/// driver's in-app backend (`SuiteDriverCommands`) sees the app only through these: it knows nothing of Fabric's views.
///
/// What an outside client gets differs in one way the walk reproduces: AppKit hands it the unignored children
/// (as `NSAccessibilityUnignoredChildren` does), skipping elements that are not accessibility elements themselves.
@MainActor
package struct AccessibilityElement {
    /// The element, an object that adopts the NSAccessibility protocol.
    package let object: any NSAccessibilityProtocol

    /// The element of `object`, when it adopts the NSAccessibility protocol.
    package init?(_ object: Any) {
        guard let element = object as? any NSAccessibilityProtocol else {
            return nil
        }
        self.object = element
    }

    /// Its role (`AXRole`), empty when it has none.
    package var role: String { object.accessibilityRole()?.rawValue ?? "" }
    /// Its subrole (`AXSubrole`).
    package var subrole: String { object.accessibilitySubrole()?.rawValue ?? "" }
    /// Its title (`AXTitle`).
    package var title: String { object.accessibilityTitle() ?? "" }
    /// Its label, which clients read as `AXDescription`.
    package var label: String { object.accessibilityLabel() ?? "" }
    /// Its value (`AXValue`) as text: a string, a number's decimal form, or an attributed string's characters.
    package var value: String { Self.text(object.accessibilityValue()) }
    /// Its placeholder (`AXPlaceholderValue`).
    package var placeholder: String { object.accessibilityPlaceholderValue() ?? "" }
    /// Its help text (`AXHelp`).
    package var help: String { object.accessibilityHelp() ?? "" }
    /// Its identifier (`AXIdentifier`).
    package var identifier: String { object.accessibilityIdentifier() ?? "" }
    /// Whether it is enabled (`AXEnabled`); an element that does not say is enabled.
    package var enabled: Bool { object.isAccessibilityEnabled() }
    /// Whether it has the keyboard focus (`AXFocused`).
    package var focused: Bool { object.isAccessibilityFocused() }

    /// The texts a query's `label` matches: title, description, value, placeholder, help and identifier.
    package var labels: [String] { [title, label, value, placeholder, help, identifier].filter { !$0.isEmpty } }

    /// Its children as a client gets them; a table, outline or list without children gives its rows.
    package var children: [AccessibilityElement] {
        var found = Self.unignored(object.accessibilityChildren())
        if found.isEmpty, Self.collections.contains(role) {
            found = Self.unignored(object.accessibilityRows())
        }
        return found
    }

    /// Its parent as a client gets it: the nearest ancestor that is an accessibility element.
    package var parent: AccessibilityElement? {
        guard let parent = object.accessibilityParent() else {
            return nil
        }
        var current: Any = parent
        while let element = AccessibilityElement(current), !element.object.isAccessibilityElement(), let above = element.object.accessibilityParent() {
            current = above
        }
        return AccessibilityElement(current)
    }

    /// The names of the actions it performs, as `AXUIElementCopyActionNames` lists them to a client: AppKit's answer
    /// to the action-names request the system sends the app (`accessibilityActionNames`, read by key), which holds the
    /// standard actions the element implements and its custom actions.
    package var actions: [String] {
        guard let object = object as? NSObject else {
            return []
        }
        return object.value(forKey: "accessibilityActionNames") as? [String] ?? []
    }

    /// Whether a client may set its value (`AXUIElementIsAttributeSettable` of `AXValue`): an element of a role whose
    /// value is typed or chosen that allows its value setter.
    package var valueSettable: Bool {
        Self.settableRoles.contains(role) && object.isAccessibilitySelectorAllowed(#selector(NSAccessibilityElement.setAccessibilityValue(_:)))
    }

    /// Whether it lists `action`.
    package func performs(_ action: AccessibilityAction) -> Bool {
        actions.contains(action.rawValue)
    }

    /// Performs the action named `name` (a standard action such as `AXPress`, or a custom action's `Name:` entry or
    /// bare name); false when it does not list the action, the action has no handler, or it refused.
    package func perform(_ name: String) -> Bool {
        if let action = AccessibilityAction(rawValue: name) {
            return performs(action) && action.perform(on: object)
        }
        let wanted = name.hasPrefix("Name:") ? String(name.dropFirst(5).prefix { $0 != "\n" }) : name
        let custom = object.accessibilityCustomActions() ?? []
        guard let handler = custom.first(where: { $0.name == wanted })?.handler else {
            return false
        }
        return handler()
    }

    /// Sets its value to `text`; false when it takes no value.
    package func setValue(_ text: String) -> Bool {
        guard valueSettable else {
            return false
        }
        object.setAccessibilityValue(text)
        return true
    }

    /// Gives it the keyboard focus.
    package func focus() -> Bool {
        object.setAccessibilityFocused(true)
        return true
    }

    /// Selects `rows` in this table, outline or list.
    package func selectRows(_ rows: [AccessibilityElement]) -> Bool {
        object.setAccessibilitySelectedRows(rows.map(\.object))
        return true
    }

    /// Whether this is the same element as `other`.
    package func same(as other: AccessibilityElement) -> Bool {
        (object as AnyObject) === (other.object as AnyObject) || object.isEqual(other.object)
    }

    /// The roles whose elements give their rows when they have no children.
    static let collections: Set<String> = ["AXTable", "AXOutline", "AXList"]

    /// The roles whose value a client sets: text, numbers and choices.
    static let settableRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXSlider", "AXIncrementor"]

    /// The elements of `children` a client gets: each accessibility element, and in place of an ignored one its own
    /// unignored children.
    static func unignored(_ children: [Any]?) -> [AccessibilityElement] {
        (children ?? []).flatMap { child -> [AccessibilityElement] in
            guard let element = AccessibilityElement(child) else {
                return []
            }
            return element.object.isAccessibilityElement() ? [element] : unignored(element.object.accessibilityChildren())
        }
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

/// The standard actions an element performs, by the name a client asks for (`kAXPressAction`, ...).
package enum AccessibilityAction: String, CaseIterable, Sendable {
    /// `AXPress`.
    case press = "AXPress"
    /// `AXIncrement`.
    case increment = "AXIncrement"
    /// `AXDecrement`.
    case decrement = "AXDecrement"
    /// `AXConfirm`.
    case confirm = "AXConfirm"
    /// `AXCancel`.
    case cancel = "AXCancel"
    /// `AXShowAlternateUI`.
    case showAlternateUI = "AXShowAlternateUI"
    /// `AXShowDefaultUI`.
    case showDefaultUI = "AXShowDefaultUI"
    /// `AXRaise`.
    case raise = "AXRaise"
    /// `AXShowMenu`.
    case showMenu = "AXShowMenu"
    /// `AXPick`.
    case pick = "AXPick"
    /// `AXDelete`.
    case delete = "AXDelete"

    /// Performs it on `object`; false when the element refused or does not implement it.
    @MainActor
    func perform(on object: any NSAccessibilityProtocol) -> Bool {
        let method: (() -> Bool)? =
            switch self {
            case .press: object.accessibilityPerformPress
            case .increment: object.accessibilityPerformIncrement
            case .decrement: object.accessibilityPerformDecrement
            case .confirm: object.accessibilityPerformConfirm
            case .cancel: object.accessibilityPerformCancel
            case .showAlternateUI: object.accessibilityPerformShowAlternateUI
            case .showDefaultUI: object.accessibilityPerformShowDefaultUI
            case .raise: object.accessibilityPerformRaise
            case .showMenu: object.accessibilityPerformShowMenu
            case .pick: object.accessibilityPerformPick
            case .delete: object.accessibilityPerformDelete
            }
        return method?() ?? false
    }
}
