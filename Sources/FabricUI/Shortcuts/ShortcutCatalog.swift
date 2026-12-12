internal import FabricStrings
internal import Foundation

/// User-facing projections of the shortcut registry.
@MainActor
package enum ShortcutCatalog {
    /// A row in the shortcut panel.
    package struct Row: Identifiable, Equatable {
        /// Stable row identity.
        package let id: String
        /// Section shown over the row.
        package let section: String
        /// The command or documented action.
        package let title: String
        /// Current keys shown for the action.
        package let keys: String
        /// Whether Fabric can handle this shortcut.
        package let available: Bool
        /// The shown keys as key caps: one group per shortcut, each its modifiers then its key (`⌘` `⇧` `#`); empty
        /// for an action with no assignment.
        package let caps: [[String]]
        /// The same command can appear in Basics and in its own section.
        let commandID: String
        /// The actual assignments allow the same named-key searches as Preferences.
        let equivalents: [MenuKeyEquivalent]
    }

    /// Every published shortcut Fabric has a command for, and every assigned Fabric command with no Slack counterpart,
    /// each with the keys it shows: never a reference action Fabric lacks ("Unavailable", V3N-12) and never another
    /// keyboard layout's version of a shortcut (A143).
    package static func panelRows(
        bindings: ShortcutBindings, commands: [ShortcutCommand] = ShortcutRegistry.commands
    ) -> [Row] {
        let published = SlackShortcutCensus.rows.flatMap { source -> [Row] in
            let matching = commands.filter { $0.slackRows.contains(source.id) }
            return matching.map { command in
                let keys = bindings.shownKeys(for: command)
                let pointer = bindings.pointerGesture(for: command)
                let id = matching.count == 1 ? "slack.\(source.id)" : "slack.\(source.id).\(command.id)"
                return Row(
                    id: id, section: shownSection(source.section), title: panelTitle(command), keys: keyLabels(keys, pointer: pointer),
                    available: true, caps: keyCaps(keys, pointer: pointer), commandID: command.id, equivalents: keys)
            }
        }
        let further = commands.filter { $0.slackRows.isEmpty && $0.id != WindowShortcuts.mentionsFilter.id }.compactMap { command -> Row? in
            let keys = bindings.shownKeys(for: command)
            let pointer = bindings.pointerGesture(for: command)
            guard !keys.isEmpty || pointer != nil else { return nil }
            return Row(
                id: command.id, section: L10n.shortcutsFurther(), title: panelTitle(command), keys: keyLabels(keys, pointer: pointer), available: true,
                caps: keyCaps(keys, pointer: pointer), commandID: command.id, equivalents: keys)
        }
        return published + further
    }

    /// `keys` and `pointer` as key caps, as Slack's panel caps them: ⌘, then the other modifiers by name, then the key.
    package static func keyCaps(_ keys: [MenuKeyEquivalent], pointer: ShortcutPointerGesture? = nil) -> [[String]] {
        var caps = keys.map(\.caps)
        if let pointer {
            caps.append(Array(MenuKeyEquivalent("x", pointer.modifiers).caps.dropLast()) + [L10n.shortcutPointerClick()])
        }
        return caps
    }

    /// A reference section as the panel heads it: the reference's own section names, never another app's name (A142).
    package static func shownSection(_ section: String) -> String {
        switch section {
        case "Slack basics": "Basics"
        case "Help article and linked keyboard guide": "More shortcuts"
        default: section
        }
    }

    /// A reference action as the panel names it when no Fabric command takes it: Fabric's name where the reference names
    /// its own app (A142).
    package static func shownTitle(_ title: String) -> String {
        switch title {
        case "Quit Slack": "Quit Fabric"
        case "Reload the current Slack window": "Reload the current window"
        default: title
        }
    }

    /// Help names the focus requirement of divider shortcuts.
    private static func panelTitle(_ command: ShortcutCommand) -> String {
        let name = title(command)
        return command.scope == .sidebarDivider ? name + " (when the sidebar divider is focused)" : name
    }

    /// The localized command name displayed in Settings.
    package static func title(_ command: ShortcutCommand) -> String {
        switch command.title {
        case .key(let key): L10nResolver.main.render(key, arguments: [])
        case .space(let slot): L10n.menuSpace(number: slot.rawValue)
        case .pinned(let place): L10n.menuGoToPinned(number: place.rawValue)
        }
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
