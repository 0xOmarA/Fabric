package import AppKit
internal import FabricUI

/// Help › Fabric Help: a window listing every menu command that has a keyboard shortcut, read from the main menu Fabric
/// builds (ES 1.8.8: every command is a menu item, so the menus are the reference), as "Menu › Command  shortcut" lines.
/// Fabric ships no help book, so this is the help that cannot fall out of date.
///
/// ```swift
/// let help = HelpWindowController(menu: MainMenuBuilder.build().menu)
/// help.showWindow(nil)
/// ```
package final class HelpWindowController: NSWindowController {
    /// The lines the window lists, one per command with a shortcut.
    package let lines: [String]

    /// A window over the commands of `menu`.
    package init(menu: NSMenu) {
        lines = Self.lines(of: menu)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 560), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = AppCopy.helpTitle
        window.isReleasedWhenClosed = false
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 480, height: 560))
        scroll.hasVerticalScroller = true
        let text = NSTextView(frame: scroll.bounds)
        text.isEditable = false
        text.autoresizingMask = [.width]
        text.string = ([AppCopy.helpIntroduction, ""] + lines).joined(separator: "\n")
        text.setAccessibilityLabel(AppCopy.helpTitle)
        scroll.documentView = text
        window.contentView = scroll
        super.init(window: window)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The "Menu › Command  shortcut" lines of `menu`'s items that have a key equivalent, in menu order.
    package static func lines(of menu: NSMenu) -> [String] {
        menu.items.flatMap { top -> [String] in
            guard let submenu = top.submenu else {
                return []
            }
            return items(of: submenu).compactMap { item in
                guard !item.keyEquivalent.isEmpty else {
                    return nil
                }
                return "\(submenu.title) › \(item.title)  \(shortcut(of: item))"
            }
        }
    }

    /// Every item of `menu` and its submenus, depth first.
    private static func items(of menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item in [item] + (item.submenu.map(items(of:)) ?? []) }
    }

    /// The symbols of an item's shortcut, modifiers first, as macOS writes them.
    private static func shortcut(of item: NSMenuItem) -> String {
        let mask = item.keyEquivalentModifierMask
        var symbols = ""
        if mask.contains(.control) { symbols += "⌃" }
        if mask.contains(.option) { symbols += "⌥" }
        let key = item.keyEquivalent
        let shifted = mask.contains(.shift) || (key.count == 1 && key != key.lowercased())
        if shifted { symbols += "⇧" }
        if mask.contains(.command) { symbols += "⌘" }
        return symbols + keyName(key)
    }

    /// The printed name of a key equivalent.
    private static func keyName(_ key: String) -> String {
        switch key {
        case "\u{F700}": return "↑"
        case "\u{F701}": return "↓"
        case "\u{F702}": return "←"
        case "\u{F703}": return "→"
        case "\u{F72C}": return "Page Up"
        case "\u{F72D}": return "Page Down"
        case "\r": return "↩"
        case "\u{1B}": return "⎋"
        case " ": return "Space"
        default: return key.uppercased()
        }
    }
}
