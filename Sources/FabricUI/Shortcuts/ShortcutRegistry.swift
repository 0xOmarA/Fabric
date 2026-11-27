package import FabricStrings

/// The focus regions a shortcut can own.
nonisolated package enum ShortcutScope: String, CaseIterable, Hashable, Sendable {
    /// Available across the app's windows, including Settings and sheets.
    case application
    /// Anywhere in the main window.
    case window
    /// Anywhere in the main window except an active composer.
    case windowOutsideComposer
    /// The conversation header tab strip.
    case conversationTabs
    /// The main window except for the conversation header tab strip.
    case windowOutsideConversationTabs
    /// The conversation sidebar.
    case sidebar
    /// The focusable sidebar divider.
    case sidebarDivider
    /// The focused message in the transcript.
    case message
    /// A main or thread composer.
    case composer
    /// The thread panel.
    case thread
    /// Search results or the search field.
    case search
    /// Anywhere in the main window before a results page opens.
    case windowOutsideSearchResults
    /// The main window while a search results page is open.
    case searchResults
    /// A call.
    case call
    /// The separate call window.
    case callWindow
    /// The media viewer over the conversation.
    case viewer
    /// The conversation's Files tab.
    case files
    /// A sheet.
    case sheet
    /// The separate Settings window.
    case settings
    /// Sign-in, registration and first-run setup.
    case setup

    /// Whether the same focus can satisfy both scopes.
    package func overlaps(_ other: Self) -> Bool {
        if self == other || self == .application || other == .application { return true }
        if self == .sheet || other == .sheet || self == .settings || other == .settings { return false }
        if self == .window || other == .window { return true }
        if self == .callWindow || other == .callWindow { return self == .call || other == .call }
        if self == .viewer || other == .viewer { return self == .call || other == .call }
        if self == .windowOutsideSearchResults || other == .windowOutsideSearchResults {
            return self != .searchResults && other != .searchResults
        }
        if self == .searchResults || other == .searchResults { return true }
        if self == .windowOutsideConversationTabs || other == .windowOutsideConversationTabs {
            return self != .conversationTabs && other != .conversationTabs
        }
        if self == .windowOutsideComposer || other == .windowOutsideComposer {
            return self != .composer && other != .composer
        }
        return (self == .thread && [.message, .composer].contains(other))
            || (other == .thread && [.message, .composer].contains(self))
    }
}

/// A pointer shortcut represented in the registry alongside keyboard defaults.
nonisolated package enum ShortcutPointerGesture: Sendable, Hashable {
    /// A primary click with the given modifiers.
    case click(MenuModifiers)

    /// The modifiers the mouse event must carry.
    package var modifiers: MenuModifiers {
        switch self {
        case .click(let modifiers): modifiers
        }
    }
}

/// One command, including its key bindings and the Slack census rows it answers.
nonisolated package struct ShortcutCommand: Sendable {
    /// Stable command identity, independent of the localized title.
    package let id: String
    /// The command's active focus scope.
    package let scope: ShortcutScope
    /// Primary key first, followed by any aliases, then the other keyboard layouts' versions (`alternates`).
    package let defaultKeys: [MenuKeyEquivalent]
    /// The same shortcut as other keyboard layouts type it (⌘/ is ⌘ö on a German keyboard): taken like the shown keys,
    /// never listed beside them in the menus or the shortcut list, which show the command's own keys (V3N-12, A143).
    package let alternates: [MenuKeyEquivalent]
    /// The default pointer gesture, when the command has one.
    package let pointerDefault: ShortcutPointerGesture?
    /// The row numbers from the Slack Mac census.
    package let slackRows: [Int]
    /// The menu action or scoped registration that implements this command.
    package let action: MenuItemAction
    /// The title used by the menu and the shortcut panel.
    package let title: MenuTitle
    /// The existing menu's feature trace.
    package let trace: MenuTrace
    /// For a scoped command with modifier keys, the menu where it appears.
    package let menu: MenuRole?

    /// A command with a registered handler in its owning window.
    package init(
        _ id: String, title: L10nKey, keys: [MenuKeyEquivalent], alternates: [MenuKeyEquivalent] = [], scope: ShortcutScope,
        slackRows: [Int] = [], menu: MenuRole? = nil, pointerDefault: ShortcutPointerGesture? = nil
    ) {
        self.init(
            id, title: .key(title), keys: keys, alternates: alternates, scope: scope, slackRows: slackRows, action: .shortcut(id), menu: menu,
            pointerDefault: pointerDefault)
    }

    /// A command that uses an existing action and menu item.
    package init(
        _ id: String, title: MenuTitle, keys: [MenuKeyEquivalent], alternates: [MenuKeyEquivalent] = [], scope: ShortcutScope = .window,
        slackRows: [Int] = [], action: MenuItemAction, trace: MenuTrace = .platform, menu: MenuRole? = nil,
        pointerDefault: ShortcutPointerGesture? = nil
    ) {
        self.id = id
        self.title = title
        self.defaultKeys = keys + alternates
        self.alternates = alternates
        self.pointerDefault = pointerDefault
        self.scope = scope
        self.slackRows = slackRows
        self.action = action
        self.trace = trace
        self.menu = menu
    }

    /// The menu that shows this scoped command when it has modifier keys.
    package var resolvedMenu: MenuRole {
        if let menu { return menu }
        switch scope {
        case .application, .window, .windowOutsideComposer, .windowOutsideSearchResults, .windowOutsideConversationTabs, .conversationTabs, .sidebar, .sidebarDivider, .viewer, .files, .settings: return .view
        case .message, .thread: return .conversation
        case .composer: return .format
        case .search, .searchResults: return .find
        case .call, .callWindow, .sheet: return .window
        case .setup: return .file
        }
    }

    /// The primary menu entry, with an equivalent only when the command carries modifiers.
    package var menuItem: MenuItemSpec {
        MenuItemSpec(title: title, key: defaultKeys.first { !$0.modifiers.isEmpty }, action: action, trace: trace, shortcutID: id)
    }
}

/// The commands available to the app and its menu, documentation and shortcut help.
nonisolated package enum ShortcutRegistry {
    /// All commands, in declaration order within each scope.
    package static let commands = WindowShortcuts.commands + ComposerShortcuts.commands + NavigationShortcuts.commands
        + MessageShortcuts.commands + SearchCallFileShortcuts.commands

    /// Commands whose actions are supplied by their window.
    package static let registered = commands.filter {
        if case .shortcut = $0.action { return true }
        return false
    }

    /// Commands with keys that conflict while both scopes can have focus.
    package static func conflicts(in commands: [ShortcutCommand]) -> [String] {
        var conflicts: [String] = []
        for (index, command) in commands.enumerated() {
            for other in commands.dropFirst(index + 1) where command.scope.overlaps(other.scope) {
                for key in command.defaultKeys where other.defaultKeys.contains(key) {
                    conflicts.append("\(key): \(command.id), \(other.id)")
                }
            }
        }
        return conflicts
    }
}
