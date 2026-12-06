package import AppKit

/// Fabric's menu item styles (C65).
extension NSMenuItem {
    /// Draws the item's title in `destructive`, in the menu's own font (C65: the destructive item that ends a context menu
    /// or the header's ⋯ menu; menu-bar menus keep the system's colour, 3.29.2).
    ///
    /// ```swift
    /// leave.drawsAsDestructive()
    /// ```
    package func drawsAsDestructive() {
        attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: FabricColor.color(.destructive), .font: NSFont.menuFont(ofSize: 0)])
        // AppKit names an item by its action's selector unless it is given a name.
        if identifier == nil || identifier?.rawValue == action.map(NSStringFromSelector) {
            identifier = MenuCard.destructive
        }
    }
}
