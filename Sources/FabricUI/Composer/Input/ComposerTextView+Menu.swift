package import AppKit
internal import FabricStrings

/// The message box's right-click menu (DESIGN.md C55): the text view's own menu with a palette row of Bold, Italic,
/// Underline and Strikethrough at its top, each the formatting row's action on the selection, and without Text Effects,
/// which the composer's formats do not hold.
extension ComposerTextView {
    /// The text view's menu with the palette row first and Text Effects left out.
    override package func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        for item in menu.items.reversed() where Self.isTextEffects(item) {
            menu.removeItem(item)
        }
        menu.insertItem(.separator(), at: 0)
        menu.insertItem(formatPalette(), at: 0)
        return menu
    }

    /// The palette row: one item holding the four inline formats as a palette, each sent to this text view.
    private func formatPalette() -> NSMenuItem {
        let palette = NSMenu()
        palette.presentationStyle = .palette
        let formats: [ComposerFormat] = [.bold, .italic, .underline, .strikethrough]
        let bindings = shortcutBindings
        for format in formats {
            let command = ComposerShortcuts.command(for: format)
            guard case .fabric(let action, _) = command.action else { continue }
            let label = format.commandName
            let item = NSMenuItem(title: label, action: action.selector, keyEquivalent: "")
            item.target = self
            item.image = FabricSymbol.image(SymbolUse(format.symbol, 15))
            item.toolTip = ShortcutCatalog.hint(for: command, title: label, bindings: bindings)
            bindings.observe(item) { [weak item, weak bindings] in
                guard let bindings else { return }
                item?.toolTip = ShortcutCatalog.hint(for: command, title: label, bindings: bindings)
            }
            palette.addItem(item)
        }
        let holder = NSMenuItem(title: L10n.composerFormatting(), action: nil, keyEquivalent: "")
        holder.submenu = palette
        holder.identifier = ComposerTextView.formatPaletteIdentifier
        return holder
    }

    /// The palette row's identifier, which tests and the menu's own checks read.
    package static let formatPaletteIdentifier = NSUserInterfaceItemIdentifier("fabric.composer.format-palette")

    /// Whether `item` is the system's Text Effects submenu: by its title, or by a submenu whose actions are text effects.
    static func isTextEffects(_ item: NSMenuItem) -> Bool {
        if item.title.localizedCaseInsensitiveContains("Text Effects") {
            return true
        }
        return item.submenu?.items.contains { entry in
            entry.action.map { NSStringFromSelector($0).localizedCaseInsensitiveContains("effect") } ?? false
        } ?? false
    }
}
