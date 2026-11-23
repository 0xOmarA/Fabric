public import AppKit

/// One keyboard stop whose children belong to the same action, such as a pin card with internal buttons.
open class KeyboardFocusScopeView: NSView {
    /// Whether a focus traversal continues inside this view. Native controls already form their own scope.
    package static func includesChildren(of view: NSView) -> Bool {
        !(view is KeyboardFocusScopeView) && !(view is NSControl)
    }
}
