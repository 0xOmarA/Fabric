internal import ApplicationServices

/// The Accessibility C calls that return their results through out-pointers, and the one Core Foundation cast that
/// Swift cannot express safely: the only `unsafe` code of the test driver (backbone 1.6, change record CR-W0-10).
///
/// `AXUIElementCopyAttributeValue` and `AXUIElementCopyActionNames` have no pointer-free variant, and a `CFTypeRef`
/// holding an `AXUIElement` can only be narrowed with an unchecked downcast (the checked `as?` is refused because a
/// Core Foundation cast "always succeeds"), so the type identifier is compared first. Every other Accessibility call
/// the driver makes takes and returns plain values and lives outside this file.
enum AccessibilityCalls {
    /// The value of `attribute`, or nothing when the element has no such attribute or did not answer.
    static func copyAttribute(_ attribute: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        let error = unsafe AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard error == .success else {
            return nil
        }
        return value
    }

    /// The names of the actions the element supports, including custom actions spelled
    /// `Name:<title>\nTarget:…\nSelector:…`; empty when it supports none or did not answer.
    static func copyActionNames(of element: AXUIElement) -> [String] {
        var names: CFArray?
        let error = unsafe AXUIElementCopyActionNames(element, &names)
        guard error == .success, let names else {
            return []
        }
        return (names as? [String]) ?? []
    }

    /// `value` as an element when it is one.
    static func element(from value: CFTypeRef) -> AXUIElement? {
        guard CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafe unsafeDowncast(value, to: AXUIElement.self)
    }
}
