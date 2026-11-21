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
    }

    /// Every published shortcut and every assigned Fabric command with no Slack counterpart.
    package static func panelRows(
        bindings: ShortcutBindings, commands: [ShortcutCommand] = ShortcutRegistry.commands
    ) -> [Row] {
        let published = SlackShortcutCensus.rows.map { source in
            let matching = commands.filter { $0.slackRows.contains(source.id) }
            let keys = matching.flatMap { bindings.keys(for: $0) }
            let original = source.keys.replacingOccurrences(of: "&#96;", with: "`")
                .replacingOccurrences(of: "&#92;", with: "\\")
            let pointer = matching.compactMap { bindings.pointerGesture(for: $0) }.first
            let shown = matching.isEmpty ? original : keyLabels(keys, pointer: pointer)
            let name = matching.first.map(title) ?? source.title
            return Row(id: "slack.\(source.id)", section: source.section, title: name, keys: shown, available: !matching.isEmpty)
        }
        let further = commands.filter { $0.slackRows.isEmpty }.compactMap { command -> Row? in
            let keys = bindings.keys(for: command)
            let pointer = bindings.pointerGesture(for: command)
            guard !keys.isEmpty || pointer != nil else { return nil }
            return Row(id: command.id, section: L10n.shortcutsFurther(), title: title(command), keys: keyLabels(keys, pointer: pointer), available: true)
        }
        return published + further
    }

    /// The localized command name displayed in Settings.
    package static func title(_ command: ShortcutCommand) -> String {
        switch command.title {
        case .key(let key): L10nResolver.main.render(key, arguments: [])
        case .space(let slot): L10n.menuSpace(number: slot.rawValue)
        case .pinned(let place): L10n.menuGoToPinned(number: place.rawValue)
        }
    }

    /// Appends the current keys to the title of a control's tooltip.
    package static func hint(
        for command: ShortcutCommand, title: String, bindings: ShortcutBindings = .shared
    ) -> String {
        let name = VoiceOverText.withoutKeys(title)
        let keys = bindings.keys(for: command)
        return keys.isEmpty ? name : name + " " + keyLabels(keys)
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
