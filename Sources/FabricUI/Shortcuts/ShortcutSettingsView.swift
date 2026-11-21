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
            TextField(L10n.shortcutsSearch(), text: $query)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(L10n.shortcutsSearch())
            Button(L10n.shortcutsRestoreDefaults()) { prompt = .restore(bindings.changedCount) }
                .accessibilityLabel(L10n.shortcutsRestoreDefaults())
                .disabled(bindings.changedCount == 0)
            ForEach(ShortcutScope.allCases.filter { $0 != .windowOutsideComposer }, id: \.self) { scope in
                let commands = visibleCommands(in: scope)
                FormSection(hasRows: !commands.isEmpty, description: nil as Text?) {
                    Text(scope.title).font(.headline).accessibilityAddTraits(.isHeader)
                } content: {
                    ForEach(commands, id: \.id) { command in
                        row(command)
                    }
                }
            }
        }
        .alert(prompt?.title ?? "", isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } }), presenting: prompt) { choice in
            switch choice {
            case .restore:
                Button(L10n.shortcutsRestoreConfirm(), role: .destructive) { bindings.restoreDefaults() }
                    .accessibilityLabel(L10n.shortcutsRestoreConfirm())
            case .move(let command, let keys, _):
                Button(L10n.shortcutsMove()) { bindings.set(keys, for: command, movingConflicts: true) }
                    .accessibilityLabel(L10n.shortcutsMove())
            case .invalid:
                EmptyView()
            }
            Button(L10n.shortcutsCancel(), role: .cancel) {}
                .accessibilityLabel(L10n.shortcutsCancel())
        } message: { choice in
            Text(choice.message)
        }
    }

    /// The commands shown in the requested group after filtering by name or keys.
    private func visibleCommands(in scope: ShortcutScope) -> [ShortcutCommand] {
        ShortcutRegistry.commands.filter { command in
            let group = command.scope == .windowOutsideComposer ? .window : command.scope
            guard group == scope else { return false }
            return query.isEmpty || ShortcutCatalog.title(command).localizedCaseInsensitiveContains(query)
                || bindings.keys(for: command).contains { $0.matchesSearch(query) }
                || command.defaultKeys.contains { $0.matchesSearch(query) }
        }
    }

    /// A command's name, live assignments, default and reset controls.
    private func row(_ command: ShortcutCommand) -> some View {
        let keys = bindings.keys(for: command)
        let name = ShortcutCatalog.title(command)
        return LabeledFormRow(
            style: .value, label: Text(name), help: Text(L10n.shortcutsDefault(keys: ShortcutCatalog.keyLabels(command.defaultKeys)))
        ) {
            HStack {
                ShortcutRecorder(label: ShortcutCatalog.keyLabels(keys), commandID: command.id, commandName: name) { key in
                    propose([key], for: command)
                }
                Spacer()
                Button(L10n.shortcutsClear()) { bindings.set([], for: command) }
                    .accessibilityLabel(L10n.shortcutsClear() + " " + name)
                    .disabled(keys.isEmpty)
                Button(L10n.shortcutsReset()) { propose(command.defaultKeys, for: command) }
                    .accessibilityLabel(L10n.shortcutsReset() + " " + name)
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
