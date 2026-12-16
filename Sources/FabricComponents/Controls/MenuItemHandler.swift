package import AppKit

/// Native menus and menu cards dispatch the same closure through AppKit.
extension NSMenuItem {
    /// A selectable menu item that owns its action for as long as it is displayed.
    @MainActor
    package convenience init(title: String, selected: Bool = false, perform: @escaping () -> Void) {
        self.init(title: title, action: nil, keyEquivalent: "")
        state = selected ? .on : .off
        onChoose(perform)
    }

    /// Binds a styled item. AppKit keeps the target weakly, so this uses the item's represented object
    /// to retain it. Capture the owner weakly when it also owns the menu.
    @MainActor
    package func onChoose(_ perform: @escaping () -> Void) {
        let handler = MenuItemHandler(perform)
        representedObject = handler
        target = handler
        action = #selector(MenuItemHandler.choose(_:))
    }
}

/// The target for a single menu item's closure.
@MainActor
private final class MenuItemHandler: NSObject {
    /// What choosing the item does.
    private let perform: () -> Void

    /// Keeps the closure alive with its item.
    init(_ perform: @escaping () -> Void) {
        self.perform = perform
    }

    /// AppKit sends this after tracking ends.
    @objc func choose(_ item: NSMenuItem) {
        if item.isEnabled { perform() }
    }
}
