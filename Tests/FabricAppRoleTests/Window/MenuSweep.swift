import AppKit
import FabricAppRole
import FabricUI

/// The menu bar of the production window as AppKit would offer it now (DESIGN.md 3.29.2, 3.29.11): every item of every
/// menu after the menu's own `menuNeedsUpdate(_:)`, with the object its action reaches and whether that object enables
/// it.
///
/// The target is found the way `NSApplication.target(forAction:to:from:)` finds it for the key window, which an
/// off-screen window never is: the item's own target when it has one, else the first object of the responder chain
/// from `responder` (the window's first responder) that answers the action, then the window's delegate, the
/// application and its delegate. With `sheet` up on the window, the sheet is the key window and the window the main
/// one, so the search first runs through the sheet's responder chain from its first responder and the sheet's
/// delegate, as AppKit's does. The enabled state is that target's `validateMenuItem(_:)` (or
/// `validateUserInterfaceItem(_:)`), as AppKit's automatic enabling asks it; an item with no target is disabled.
@MainActor
struct MenuSweep {
    /// One item as the sweep found it.
    struct Entry: CustomStringConvertible {
        /// The menus above it and its title: "Conversation › Reply…".
        let path: String
        /// The item.
        let item: NSMenuItem
        /// Whether it is hidden, itself or under a hidden holder.
        let hidden: Bool
        /// The object its action reaches, if any.
        let target: AnyObject?
        /// Whether that object enables it.
        let enabled: Bool

        /// The action as a Fabric action, if it is one.
        var action: FabricMenuAction? {
            item.action.flatMap(FabricMenuAction.init(selector:))
        }

        /// A line for a failure message.
        var description: String {
            let state = hidden ? "hidden" : target == nil ? "no target" : enabled ? "enabled" : "disabled"
            return "\(path) [\(state)\(target.map { " → \(type(of: $0))" } ?? "")]"
        }
    }

    /// The window whose bar is swept.
    let window: MainWindowController
    /// A sheet up on the window, the key window while it shows.
    var sheet: NSWindow?

    /// Every item of the bar, depth first, separators and the system's Services submenu left out; a submenu's holder
    /// is listed before its items.
    func entries(from responder: NSResponder?) -> [Entry] {
        let composer = responder as? ComposerTextView
        let readPasteboard = composer?.pasteboardForReading
        let pasteboard = composer.map { _ in
            let board = NSPasteboard(name: NSPasteboard.Name("fabric.test.menu.\(UUID().uuidString)"))
            board.clearContents()
            board.setString("Text for the menu validation fixture", forType: .string)
            return board
        }
        if let pasteboard { composer?.pasteboardForReading = { pasteboard } }
        defer {
            if let readPasteboard { composer?.pasteboardForReading = readPasteboard }
            pasteboard?.releaseGlobally()
        }
        return window.menuBar.menu.items.flatMap { top in
            top.submenu.map { entries(of: $0, path: [$0.title], under: false, from: responder) } ?? []
        }
    }

    /// The items of `menu` once it updated.
    private func entries(of menu: NSMenu, path: [String], under hiddenHolder: Bool, from responder: NSResponder?) -> [Entry] {
        menu.delegate?.menuNeedsUpdate?(menu)
        return menu.items.flatMap { item -> [Entry] in
            guard !item.isSeparatorItem, menu !== window.menuBar.servicesMenu else {
                return []
            }
            let hidden = hiddenHolder || item.isHidden
            let here = path + [item.title]
            guard let submenu = item.submenu else {
                let target = target(of: item, from: responder)
                return [Entry(path: here.joined(separator: " › "), item: item, hidden: hidden, target: target, enabled: target.map { Self.enables($0, item) } ?? false)]
            }
            let holder = Entry(path: here.joined(separator: " › "), item: item, hidden: hidden, target: nil, enabled: !submenu.items.isEmpty)
            return [holder] + entries(of: submenu, path: here, under: hidden, from: responder)
        }
    }

    /// The object `item`'s action reaches from `responder`.
    func target(of item: NSMenuItem, from responder: NSResponder?) -> AnyObject? {
        guard let action = item.action else {
            return nil
        }
        if let target = item.target {
            return target.responds(to: action) ? target : nil
        }
        if let sheet {
            var current: NSResponder? = sheet.firstResponder ?? sheet
            while let next = current {
                if next.responds(to: action) {
                    return next
                }
                current = next.value(forKey: "nextResponder") as? NSResponder
            }
            if let delegate = sheet.delegate, delegate.responds(to: action) {
                return delegate
            }
        }
        var current = responder
        while let next = current {
            if next.responds(to: action) {
                return next
            }
            // Read through key-value coding, as AppKit's responder chain holds it unretained.
            current = next.value(forKey: "nextResponder") as? NSResponder
        }
        let rest: [AnyObject?] = [window.window?.delegate, NSApplication.shared, NSApplication.shared.delegate]
        return target(of: item, chain: rest.compactMap(\.self))
    }

    /// The object `item`'s action reaches when AppKit's search finds only `chain`, in order: no window is key or main
    /// (the main window closed), so the search goes from the application to its delegate.
    func target(of item: NSMenuItem, chain: [AnyObject]) -> AnyObject? {
        guard let action = item.action else {
            return nil
        }
        if let target = item.target {
            return target.responds(to: action) ? target : nil
        }
        return chain.first { $0.responds(to: action) }
    }

    /// Whether `target` enables `item`, as AppKit's automatic enabling asks it.
    static func enables(_ target: AnyObject, _ item: NSMenuItem) -> Bool {
        if let validation = target as? any NSMenuItemValidation {
            return validation.validateMenuItem(item)
        }
        if let validation = target as? any NSUserInterfaceValidations {
            return validation.validateUserInterfaceItem(item)
        }
        return true
    }
}
