internal import FabricComponents
internal import FabricStrings
package import SwiftUI

/// The keyboard preferences for all configurable commands.
package struct ShortcutSettingsView: View {
    /// The current assignment database, shared with the menu and the dispatchers.
    private let bindings: ShortcutBindings
    /// Search by command name, default keys or current keys.
    @State private var query = ""
    /// The confirmation or explanation for the proposed change.
    @State private var prompt: Prompt?

    /// A pane over the live local assignments.
    package init(bindings: ShortcutBindings = .shared) {
        self.bindings = bindings
    }

    /// The search field, reset controls and the matching commands.
    package var body: some View {
        VStack(alignment: .leading, spacing: FormSectionMetrics.breakGap) {
            PrefsTextField(label: L10n.shortcutsSearch(), placeholder: L10n.shortcutsSearch(), text: $query)
            Button(L10n.shortcutsRestoreDefaults()) { prompt = .restore(bindings.changedCount) }
                .buttonStyle(PrefsButtonStyle()).accessibilityLabel(L10n.shortcutsRestoreDefaults())
                .disabled(bindings.changedCount == 0)
            ForEach(ShortcutScope.allCases.filter { Self.group($0) == $0 }, id: \.self) { scope in
                let commands = visibleCommands(in: scope)
                FormSection(hasRows: !commands.isEmpty, description: nil as PrefsText?) {
                    PrefsText(scope.title, role: .prefsLabel, colour: .fixed(.bodyText)).accessibilityAddTraits(.isHeader)
                } content: {
                    ForEach(commands, id: \.id) { command in
                        row(command)
                    }
                }
            }
        }
        .sheet(isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } })) {
            if let choice = prompt {
                FormSheet(choice.title, size: .compact, close: { prompt = nil }) {
                    PrefsText(choice.message, role: .prefsBody, colour: .fixed(.bodyText))
                } footer: {
                    Button(L10n.shortcutsCancel(), role: .cancel) { prompt = nil }
                        .buttonStyle(PrefsButtonStyle()).fixedSize()
                        .keyboardShortcut(.cancelAction).accessibilityLabel(L10n.shortcutsCancel())
                    switch choice {
                    case .restore:
                        Button(L10n.shortcutsRestoreConfirm(), role: .destructive) {
                            bindings.restoreDefaults()
                            prompt = nil
                        }
                        .buttonStyle(PrefsButtonStyle(.primary)).fixedSize()
                        .keyboardShortcut(.defaultAction).accessibilityLabel(L10n.shortcutsRestoreConfirm())
                    case .move(let command, let keys, _):
                        Button(L10n.shortcutsMove()) {
                            bindings.set(keys, for: command, movingConflicts: true)
                            prompt = nil
                        }
                        .buttonStyle(PrefsButtonStyle(.primary)).fixedSize()
                        .keyboardShortcut(.defaultAction).accessibilityLabel(L10n.shortcutsMove())
                    case .invalid:
                        EmptyView()
                    }
                }
            }
        }
    }

    /// The commands shown in the requested group after filtering by name or keys.
    private func visibleCommands(in scope: ShortcutScope) -> [ShortcutCommand] {
        ShortcutRegistry.commands.filter { command in
            guard Self.group(command.scope) == scope else { return false }
            return query.isEmpty || ShortcutCatalog.title(command).localizedCaseInsensitiveContains(query)
                || bindings.keys(for: command).contains { $0.matchesSearch(query) }
                || command.defaultKeys.contains { $0.matchesSearch(query) }
                || command.pointerDefault.map {
                    MenuKeyEquivalent(L10n.shortcutPointerClick().lowercased(), $0.modifiers).matchesSearch(query)
                } == true
        }
    }

    /// Shows overlapping window subsets with the other window commands.
    private static func group(_ scope: ShortcutScope) -> ShortcutScope {
        switch scope {
        case .windowOutsideComposer, .windowOutsideSearchResults, .windowOutsideConversationTabs, .conversationTabs: .window
        case .sidebarDivider: .sidebar
        case .searchResults: .search
        case .callWindow: .call
        default: scope
        }
    }

    /// A command's name, live assignments, default and reset controls.
    private func row(_ command: ShortcutCommand) -> some View {
        let keys = bindings.keys(for: command)
        let name = ShortcutCatalog.title(command)
        let pointer = bindings.pointerGesture(for: command)
        let defaults = ShortcutCatalog.keyLabels(command.defaultKeys, pointer: command.pointerDefault)
        let help = bindings.hasOverride(for: command)
            ? L10n.shortcutsCustomizedDefault(keys: defaults)
            : L10n.shortcutsDefault(keys: defaults)
        return LabeledFormRow(
            style: .value, label: PrefsText(name, role: .prefsLabel, colour: .fixed(.bodyText)),
            help: PrefsText(help, role: .prefsHelp, colour: .fixed(.metaText))
        ) {
            HStack {
                ShortcutRecorderButton.control(label: ShortcutCatalog.keyLabels(keys, pointer: pointer), commandID: command.id, commandName: name) { key in
                    propose([key], for: command)
                }
                Spacer()
                Button(L10n.shortcutsClear()) { bindings.set([], for: command) }
                    .buttonStyle(PrefsButtonStyle()).accessibilityLabel(L10n.shortcutsClear() + " " + name)
                    .disabled(keys.isEmpty && pointer == nil)
                Button(L10n.shortcutsReset()) {
                    if command.pointerDefault != nil {
                        bindings.resetPointerGesture(for: command)
                    } else {
                        propose(command.defaultKeys, for: command)
                    }
                }
                    .buttonStyle(PrefsButtonStyle()).accessibilityLabel(L10n.shortcutsReset() + " " + name)
                    .disabled(!bindings.hasOverride(for: command))
            }
        }
    }

    /// Saves a binding or presents the reason it needs confirmation or another choice.
    private func propose(_ keys: [MenuKeyEquivalent], for command: ShortcutCommand) {
        switch bindings.set(keys, for: command) {
        case .available: break
        case .conflict(let ids):
            let names = ShortcutRegistry.commands.filter { ids.contains($0.id) }.map(ShortcutCatalog.title).joined(separator: ", ")
            prompt = .move(command, keys, names)
        case .reserved:
            prompt = .invalid(L10n.shortcutsReserved())
        case .modifierRequired:
            prompt = .invalid(L10n.shortcutsModifierRequired())
        }
    }

    /// A choice that needs an explicit confirmation or explanation.
    private enum Prompt {
        /// Restore every default.
        case restore(Int)
        /// Clear conflicting commands and assign their key here.
        case move(ShortcutCommand, [MenuKeyEquivalent], String)
        /// Explain why a combination cannot be used.
        case invalid(String)

        /// The alert title.
        var title: String {
            switch self {
            case .restore: L10n.shortcutsRestoreTitle()
            case .move: L10n.shortcutsClashTitle()
            case .invalid: L10n.shortcutsInvalidTitle()
            }
        }

        /// The consequence or reason shown before the action.
        var message: String {
            switch self {
            case .restore(let count): L10n.shortcutsRestoreMessage(count: count)
            case .move(_, _, let names): L10n.shortcutsClashMessage(commands: names)
            case .invalid(let message): message
            }
        }
    }
}
