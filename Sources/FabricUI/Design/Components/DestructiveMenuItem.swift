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
        DestructiveItems.marked.add(self)
    }

    /// Whether the item draws as destructive, also when it keeps a command's identifier (the sidebar's Leave).
    package var isDrawnAsDestructive: Bool {
        identifier == MenuCard.destructive || DestructiveItems.marked.contains(self)
    }
}

/// The words of a menu card row drawn in bold, as Slack sets "away" in "Set yourself as away".
extension NSMenuItem {
    /// The part of the title the card draws in bold; nil for none.
    package var cardEmphasis: String? {
        get { CardEmphases.words.object(forKey: self) as String? }
        set { CardEmphases.words.setObject(newValue.map { $0 as NSString }, forKey: self) }
    }
}

/// The bold words of menu items, held only as long as the items.
@MainActor
private enum CardEmphases {
    static let words = NSMapTable<NSMenuItem, NSString>.weakToStrongObjects()
}

/// The items `drawsAsDestructive()` marked, held only as long as they are.
@MainActor
private enum DestructiveItems {
    static let marked = NSHashTable<NSMenuItem>.weakObjects()
}
