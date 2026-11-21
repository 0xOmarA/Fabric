package import AppKit
internal import FabricUI

/// The target of Find Next and Find Previous (Edit › Find) while the results page is open in the key window: they step
/// its results (S20, O11) whatever text view has the focus, chosen with the mouse as ⌘G already does from the keyboard
/// (`MainWindowController.installSearchShortcuts(in:)`). AppKit would send them along the responder chain to the focused
/// composer or message text, whose own find does nothing here; `FabricApplication` asks `target(for:from:in:)` first,
/// for the menu's enabling and for the choice.
///
/// ```swift
/// if let target = FindStepTarget.target(for: action, from: item, in: keyWindow) { return target }
/// ```
package final class FindStepTarget: NSObject, NSMenuItemValidation {
    /// The window whose results page steps.
    private weak var controller: MainWindowController?

    /// A target stepping `controller`'s results page.
    private init(_ controller: MainWindowController) {
        self.controller = controller
    }

    /// The target of `action` from `sender` in `window`: one while `action` is Find Next or Find Previous and the
    /// window's results page is open; nil leaves the action to AppKit's own search for a target.
    package static func target(for action: Selector, from sender: Any?, in window: NSWindow?) -> FindStepTarget? {
        guard action == #selector(NSResponder.performTextFinderAction(_:)),
            let controller = window?.windowController as? MainWindowController, controller.findStep(of: sender) != nil
        else {
            return nil
        }
        return FindStepTarget(controller)
    }

    /// The window whose results page Find Next and Find Previous step while Fabric has no key and no main window (an
    /// assistive application choosing the item while Fabric was never brought forward, the real window's check of
    /// 2026-11-19): the one window with the page open; none when no window or several have it.
    package static func steppingWindow(among windows: [NSWindow], from sender: Any?) -> NSWindow? {
        let open = windows.filter { window in (window.windowController as? MainWindowController)?.findStep(of: sender) != nil }
        return open.count == 1 ? open.first : nil
    }

    /// Steps the results page the way `sender`'s action says.
    @objc package func performTextFinderAction(_ sender: Any?) {
        guard let controller, let step = controller.findStep(of: sender) else {
            return
        }
        controller.search?.page.step(step, wrapping: true)
    }

    /// Enabled while the page is open.
    package func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        controller?.findStep(of: menuItem) != nil
    }
}
