internal import FabricStrings
internal import Foundation

/// User-facing projections of the shortcut registry.
@MainActor
package enum ShortcutCatalog {
    /// A row in the shortcut panel.
    package struct Row: Identifiable, Equatable {
        /// Stable row identity.
        package let id: String
        package let section: String
        /// The command or documented action.
        package let title: String
        /// Current keys shown for the action.
        package let keys: String
        /// The shown keys as key caps: one group per shortcut, each its modifiers then its key (`⌘` `⇧` `#`); empty
        /// for an action with no assignment.
        package let caps: [[String]]
        /// The same command can appear in Basics and in its own section.
        let commandID: String
        /// The actual assignments allow the same named-key searches as Preferences.
        let equivalents: [MenuKeyEquivalent]
    }

    /// Numbered Help entries keep their order and accessibility IDs. Other commands appear when assigned.
    package static func panelRows(
        bindings: ShortcutBindings, commands: [ShortcutCommand] = ShortcutRegistry.commands
    ) -> [Row] {
        var byPosition: [Int: [ShortcutCommand]] = [:]
        var further: [Row] = []
        func row(_ command: ShortcutCommand, id: String, section: String) -> Row {
            let keys = bindings.shownKeys(for: command)
            let pointer = bindings.pointerGesture(for: command)
            return Row(
                id: id, section: section, title: panelTitle(command), keys: keyLabels(keys, pointer: pointer),
                caps: keyCaps(keys, pointer: pointer), commandID: command.id, equivalents: keys)
        }
        for command in commands {
            if command.helpRows.isEmpty {
                guard command.id != WindowShortcuts.mentionsFilter.id,
                    !bindings.shownKeys(for: command).isEmpty || bindings.pointerGesture(for: command) != nil
                else { continue }
                further.append(row(command, id: command.id, section: L10n.shortcutsFurther()))
            } else {
                for position in command.helpRows { byPosition[position, default: []].append(command) }
            }
        }
        let primary = byPosition.sorted { $0.key < $1.key }.flatMap { position, group in
            group.map { command in
                let id = group.count == 1 ? "slack.\(position)" : "slack.\(position).\(command.id)"
                return row(command, id: id, section: section(position))
            }
        }
        return primary + further
    }

    /// `keys` and `pointer` as key caps, as Slack's panel caps them: ⌘, then the other modifiers by name, then the key.
    package static func keyCaps(_ keys: [MenuKeyEquivalent], pointer: ShortcutPointerGesture? = nil) -> [[String]] {
        var caps = keys.map(\.caps)
        if let pointer {
            caps.append(Array(MenuKeyEquivalent("x", pointer.modifiers).caps.dropLast()) + [L10n.shortcutPointerClick()])
        }
        return caps
    }

    private static func section(_ position: Int) -> String {
        switch position {
        case 1...21: "Basics"
        case 22...38: "Navigate conversations and messages"
        case 39...41: "Mark messages read or unread"
        case 42...46: "Navigate unread messages"
        case 47...50: "Switch workspaces"
        case 51...53: "Switch tabs"
        case 54...62: "Take actions on messages"
        case 63...77: "Format messages"
        case 98...103: "More shortcuts"
        case 104...105: "App menu"
        case 106...111: "Edit menu"
        case 112...116: "View menu"
        case 117...118: "Window menu"
        case 119...126: "Additional desktop and accessibility shortcuts"
        default: L10n.shortcutsFurther()
        }
    }

    /// Help names the focus requirement of divider shortcuts.
    private static func panelTitle(_ command: ShortcutCommand) -> String {
        let name = title(command)
        return command.scope == .sidebarDivider ? name + " (when the sidebar divider is focused)" : name
    }

    /// The localized command name displayed in Settings.
    package static func title(_ command: ShortcutCommand) -> String {
        command.title.label(resolver: .main)
    }

    /// The binding texts shown in a Settings row.
    package struct Assignment {
        /// The keys and pointer gesture that currently act.
        package let current: String
        /// The command's shipped keys or pointer gesture.
        package let defaults: String
        /// Whether this installation has a choice of its own.
        package let customized: Bool
    }

    /// Returns the row's current and shipped labels from the supplied binding store.
    package static func assignment(for command: ShortcutCommand, bindings: ShortcutBindings) -> Assignment {
        Assignment(
            current: keyLabels(bindings.shownKeys(for: command), pointer: bindings.pointerGesture(for: command)),
            defaults: keyLabels(command.defaultKeys.filter { !command.alternates.contains($0) }, pointer: command.pointerDefault),
            customized: bindings.hasOverride(for: command))
    }

    /// Appends the current keys to the title of a control's tooltip.
    package static func hint(
        for command: ShortcutCommand, title: String, bindings: ShortcutBindings = .shared
    ) -> String {
        let name = VoiceOverText.withoutKeys(title)
        let keys = bindings.shownKeys(for: command)
        return keys.isEmpty ? name : name + " " + keyLabels(keys)
    }

    /// Slack's tooltip for a control that runs `command`: `title`, an optional quieter line and its shortcut's keys.
    package static func tooltip(
        for command: ShortcutCommand, title: String, subtitle: String? = nil, placement: TooltipPlacement? = nil,
        bindings: ShortcutBindings = .shared
    ) -> SlackTooltip {
        SlackTooltip(title, subtitle: subtitle, keys: bindings.shownKeys(for: command).first?.caps ?? [], placement: placement)
    }

    /// The current assignments as visible keys.
    package static func keyLabels(_ keys: [MenuKeyEquivalent], pointer: ShortcutPointerGesture? = nil) -> String {
        var labels = keys.map(\.display)
        if let pointer {
            labels.append(MenuKeyEquivalent("", pointer.modifiers).description + L10n.shortcutPointerClick())
        }
        return labels.isEmpty ? L10n.shortcutsUnbound() : labels.joined(separator: ", ")
    }
}

/// The name of a scope in the keyboard preferences.
extension ShortcutScope {
    /// A localized section title.
    package var title: String {
        switch self {
        case .application: L10n.shortcutScopeApplication()
        case .window, .windowOutsideComposer, .windowOutsideSearchResults, .windowOutsideConversationTabs, .conversationTabs: L10n.shortcutsScopeWindow()
        case .sidebar, .sidebarDivider: L10n.shortcutsScopeSidebar()
        case .message: L10n.shortcutsScopeMessage()
        case .composer: L10n.shortcutsScopeComposer()
        case .thread: L10n.shortcutsScopeThread()
        case .search, .searchResults: L10n.shortcutsScopeSearch()
        case .viewer: L10n.shortcutViewerScope()
        case .files: L10n.headerTabFiles()
        case .call, .callWindow: L10n.shortcutsScopeCall()
        case .setup: L10n.shortcutSetupScope()
        case .settings: L10n.menuSettings()
        case .sheet: L10n.shortcutsScopeSheet()
        }
    }
}
