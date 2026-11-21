public import AppKit

/// A native command has a stable identifier, display name and a capability-approved action.
package struct NativeMenuCommand {
    /// The command identifier in the caller's vocabulary.
    package let id: String
    /// The visible and spoken menu title.
    package let title: String
    /// The optional key equivalent installed by the host.
    package let key: String
    /// Whether the menu shows the selected mark beside the title.
    package let isSelected: Bool
    /// The available action, or nil for a disabled item.
    package let perform: (() -> Void)?

    /// Identifies and describes a command. The caller chooses whether it can be performed.
    package init(id: String, title: String, key: String = "", isSelected: Bool = false, perform: (() -> Void)?) {
        self.id = id
        self.title = title
        self.key = key
        self.isSelected = isSelected
        self.perform = perform
    }
}

/// Describes the visible order of a native command menu and its submenus.
package indirect enum CommandMenuEntry {
    /// An actionable or disabled item.
    case command(NativeMenuCommand)
    /// A dividing line.
    case separator
    /// A named submenu.
    case submenu(title: String, entries: [CommandMenuEntry])
}

/// Owns the AppKit menu and the targets that keep its commands alive for native keyboard and accessibility tracking.
/// Retain the model beside its menu in the presenting host.
package final class CommandMenu {
    /// The menu passed to a native select or pop-up presenter.
    package let native = NSMenu()
    /// Target-action receivers, which AppKit's menu items hold weakly.
    private var targets: [CommandMenuTarget] = []

    /// Builds a native menu in the caller's order.
    package init(_ entries: [CommandMenuEntry]) {
        add(entries, to: native)
    }

    /// Rebuilds the closed menu when its capability or selection changes.
    package func show(_ entries: [CommandMenuEntry]) {
        native.removeAllItems()
        targets.removeAll()
        add(entries, to: native)
    }

    /// Shares item construction and enabled policy between a menu and its submenus.
    private func add(_ entries: [CommandMenuEntry], to menu: NSMenu) {
        menu.autoenablesItems = false
        for entry in entries {
            switch entry {
            case .separator:
                menu.addItem(.separator())
            case .submenu(let title, let entries):
                let submenu = NSMenu(title: title)
                add(entries, to: submenu)
                let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                parent.submenu = submenu
                menu.addItem(parent)
            case .command(let command):
                let item = NSMenuItem(title: command.title, action: #selector(CommandMenuTarget.invoke(_:)), keyEquivalent: command.key)
                item.identifier = NSUserInterfaceItemIdentifier(command.id)
                if let perform = command.perform {
                    let receiver = CommandMenuTarget(perform)
                    targets.append(receiver)
                    item.target = receiver
                }
                item.isEnabled = command.perform != nil
                item.state = command.isSelected ? .on : .off
                menu.addItem(item)
            }
        }
    }
}

/// Routes native menu activation through the same capability-approved command.
@MainActor
private final class CommandMenuTarget: NSObject {
    /// The current host action.
    private let perform: () -> Void

    /// Keeps the command alive for the installed menu item's target.
    init(_ perform: @escaping () -> Void) {
        self.perform = perform
        super.init()
    }

    /// Performs an enabled item and ignores any stale disabled invocation.
    @objc func invoke(_ item: NSMenuItem) {
        if item.isEnabled {
            perform()
        }
    }
}
