internal import FabricComponents
internal import FabricStrings
package import SwiftUI

/// The keyboard preferences for all configurable commands.
package struct ShortcutSettingsView: View {
    /// The current assignment database, shared with the menu and the dispatchers.
    private let bindings: ShortcutBindings
    private let scroll: ScrollViewProxy
    /// Search by command name, default keys or current keys.
    @State private var query = ""
    /// The confirmation or explanation for the proposed change.
    @State private var prompt: Prompt?

    @Environment(\.fabricContrast) private var contrast

    /// A pane over the live local assignments.
    package init(scroll: ScrollViewProxy, bindings: ShortcutBindings = .shared) {
        self.scroll = scroll
        self.bindings = bindings
    }

    /// The search field, reset controls and the matching commands.
    package var body: some View {
        let exit: (() -> Void)? = query.isEmpty ? nil : { clearSearch() }
        LazyVStack(alignment: .leading, spacing: FormSectionMetrics.breakGap) {
            HStack(spacing: 12) {
                FocusedTextInput { focus in
                    HStack(spacing: 8) {
                        glyph(.search).accessibilityHidden(true)
                        PrefsTextField(label: L10n.shortcutsSearch(), placeholder: L10n.shortcutsSearchHint(), text: $query,
                                       focused: focus, clearsSearchOnEscape: true)
                        if let exit {
                            clearButton(L10n.shortcutClearSearch(), action: exit)
                        }
                    }
                    .prefsField(focused: focus.wrappedValue)
                }
                Button(L10n.shortcutsRestoreDefaults(), action: askToRestore)
                    .buttonStyle(PrefsButtonStyle())
                    .fixedSize()
                    .accessibilityLabel(L10n.shortcutsRestoreDefaults())
                    .disabled(bindings.changedCount == 0)
            }
            if case .restore? = prompt, let prompt {
                confirmation(for: prompt)
            }
            matchingCommands
        }
        .onChange(of: query) { cancelPrompt() }
        .background(FormSheetShortcutHost(actions: [
            SheetShortcutAction(SearchCallFileShortcuts.restoreShortcutDefaults,
                                enabled: bindings.changedCount != 0, perform: askToRestore),
        ], bindings: bindings).frame(width: 0, height: 0))
    }

    /// Empty search results offer a way back to the full command list.
    @ViewBuilder private var matchingCommands: some View {
        let groups = commandsByScope()
        if groups.isEmpty {
            PrefsStatusLine(L10n.shortcutsNoMatches(), button: PrefsButton(L10n.shortcutClearSearch(), action: clearSearch))
        }
        ForEach(ShortcutScope.allCases.filter { groups[$0] != nil }, id: \.self) { scope in
            let commands = groups[scope] ?? []
            FormSection(hasRows: true, description: nil as PrefsText?) {
                PrefsText(scope.title, role: .prefsLeadTitle, colour: .fixed(.bodyText)).accessibilityAddTraits(.isHeader)
            } content: {
                LazyVStack(alignment: .leading, spacing: 0) {
                    rule
                    ForEach(commands, id: \.id) { command in
                        row(command)
                        rule
                    }
                }
            }
        }
    }

    private var rule: some View {
        Rectangle().fill(contrast.colour(.shortcutRule)).frame(height: 1)
    }

    private func glyph(_ icon: IconOutline) -> some View {
        Image(nsImage: icon.image(side: 16)).renderingMode(.template)
            .foregroundStyle(contrast.colour(.quietIconGlyph))
    }

    private func clearButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { glyph(.close).frame(width: 28, height: 28) }
            .buttonStyle(PrefsPlainButtonStyle()).help(label).accessibilityLabel(label)
    }

    /// Places the confirmation or explanation next to the affected controls.
    private func confirmation(for choice: Prompt) -> some View {
        let target = "shortcut-prompt-" + (choice.commandID ?? SearchCallFileShortcuts.restoreShortcutDefaults.id)
        return VStack(alignment: .leading, spacing: 10) {
            PrefsText(choice.title, role: .prefsLabel, colour: .fixed(.bodyText)).accessibilityAddTraits(.isHeader)
            PrefsText(choice.message, role: .prefsBody, colour: .fixed(.bodyText))
            HStack {
                Button(L10n.shortcutsCancel(), role: .cancel, action: cancelPrompt)
                    .buttonStyle(PrefsButtonStyle()).fixedSize()
                    .keyboardShortcut(.cancelAction).accessibilityLabel(L10n.shortcutsCancel())
                switch choice {
                case .restore:
                    Button(L10n.shortcutsRestoreConfirm(), role: .destructive, action: restoreDefaults)
                        .buttonStyle(PrefsButtonStyle(.primary)).fixedSize()
                        .keyboardShortcut(.defaultAction).accessibilityLabel(L10n.shortcutsRestoreConfirm())
                case .move(let command, let keys, _):
                    Button(L10n.shortcutsMove()) { move(keys, to: command) }
                        .buttonStyle(PrefsButtonStyle(.primary)).fixedSize()
                        .keyboardShortcut(.defaultAction).accessibilityLabel(L10n.shortcutsMove())
                case .invalid:
                    EmptyView()
                }
            }
        }
        .padding(.vertical, 6)
        .background(FormSheetShortcutHost(actions: confirmationActions(for: choice), bindings: bindings).frame(width: 0, height: 0))
        .id(target)
        .onAppear { scroll.scrollTo(target) }
    }

    /// Presents the current number of overrides before restoring defaults.
    private func askToRestore() {
        prompt = .restore(bindings.changedCount)
    }

    /// Closes the current confirmation or explanation.
    private func cancelPrompt() {
        prompt = nil
    }

    /// Restores the layout after the confirmation is accepted.
    private func restoreDefaults() {
        bindings.restoreDefaults()
        cancelPrompt()
    }

    /// Transfers the keys after the confirmation is accepted.
    private func move(_ keys: [MenuKeyEquivalent], to command: ShortcutCommand) {
        bindings.set(keys, for: command, movingConflicts: true)
        cancelPrompt()
    }

    /// The keyboard actions of the visible prompt.
    private func confirmationActions(for choice: Prompt) -> [SheetShortcutAction] {
        let cancel = SheetShortcutAction(SearchCallFileShortcuts.cancelShortcutChange, perform: cancelPrompt)
        switch choice {
        case .restore: return [cancel, SheetShortcutAction(SearchCallFileShortcuts.confirmShortcutDefaults, perform: restoreDefaults)]
        case .move(let command, let keys, _):
            return [cancel, SheetShortcutAction(SearchCallFileShortcuts.moveShortcut) { move(keys, to: command) }]
        case .invalid: return [cancel]
        }
    }

    /// Escape clears a filter first. The next Escape can close Preferences.
    private func clearSearch() { query = "" }

    /// Filter the registry once per query and skip empty groups entirely.
    private func commandsByScope() -> [ShortcutScope: [ShortcutCommand]] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = ShortcutRegistry.commands.filter { command in
            if command.id == WindowShortcuts.mentionsFilter.id && bindings.keys(for: command).isEmpty { return false }
            return query.isEmpty || ShortcutCatalog.title(command).localizedCaseInsensitiveContains(query)
                || bindings.keys(for: command).contains { $0.matchesSearch(query) }
                || command.defaultKeys.contains { $0.matchesSearch(query) }
                || [bindings.pointerGesture(for: command), command.pointerDefault].compactMap { $0 }.contains {
                    MenuKeyEquivalent(L10n.shortcutPointerClick().lowercased(), $0.modifiers).matchesSearch(query)
                }
        }
        return Dictionary(grouping: matches) { Self.group($0.scope) }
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

    /// Menu actions can fall back to the last message. The corresponding
    /// message shortcut requires keyboard focus on a row.
    private static func context(for command: ShortcutCommand) -> String? {
        switch command.id {
        case WindowShortcuts.threads.id: L10n.shortcutsThreadsTab()
        case NavigationShortcuts.threadsTab.id: L10n.shortcutsThreadsAlternate()
        case WindowShortcuts.replyInThreadEllipsis.id, WindowShortcuts.replyEllipsis.id, WindowShortcuts.tapback.id:
            L10n.shortcutsSelectedOrLatest()
        case MessageShortcuts.thread.id, MessageShortcuts.react.id: L10n.shortcutsFocusedMessage()
        default: nil
        }
    }

    /// A command's name, live assignments, default and reset controls.
    private func row(_ command: ShortcutCommand) -> some View {
        let keys = bindings.keys(for: command)
        let name = ShortcutCatalog.title(command)
        let context = Self.context(for: command)
        let dismiss: (() -> Void)? = prompt?.commandID == command.id ? { cancelPrompt() } : nil
        let pointer = bindings.pointerGesture(for: command)
        let assignment = ShortcutCatalog.assignment(for: command, bindings: bindings)
        let clear = {
            bindings.clear(command)
            cancelPrompt()
        }
        let reset = {
            if command.pointerDefault != nil {
                bindings.resetPointerGesture(for: command)
                cancelPrompt()
            } else {
                propose(command.defaultKeys, for: command)
            }
        }
        let canClear = !keys.isEmpty || pointer != nil
        let rowActions: [ShortcutEditorRowAction: (() -> Void)?] = [
            .clear: canClear ? clear : nil,
            .reset: assignment.customized ? reset : nil,
        ]
        let words = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(ShortcutHelpView.title(name, marking: words, contrast: contrast))
                    .font(Font(FabricFont.font(.prefsBody)))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                ShortcutRecorder(
                    label: assignment.current, commandID: command.id, commandName: context.map { name + ", " + $0 } ?? name,
                    record: { propose([$0], for: command) },
                    recordClick: command.pointerDefault == nil ? nil : { bindings.setClick($0, for: command) },
                    dismissPrompt: dismiss,
                    rowActions: rowActions.compactMapValues { $0 })
                    .fixedSize()
                if canClear {
                    clearButton(L10n.shortcutsClear() + " " + name, action: clear)
                } else {
                    Color.clear.frame(width: 28, height: 28)
                }
            }
            if let context {
                PrefsText(context, role: .prefsHelp, colour: .fixed(.metaText))
            }
            if assignment.customized {
                HStack(spacing: 12) {
                    PrefsText(L10n.shortcutsCustomizedDefault(keys: assignment.defaults), role: .prefsHelp, colour: .fixed(.metaText))
                    Spacer(minLength: 0)
                    Button(L10n.shortcutsReset(), action: reset)
                        .buttonStyle(PrefsButtonStyle()).fixedSize()
                        .accessibilityLabel(L10n.shortcutsReset() + " " + name)
                }
            }
            if let prompt, prompt.commandID == command.id {
                confirmation(for: prompt)
            }
        }
        .padding(.vertical, 8)
    }

    /// Saves a binding or presents the reason it needs confirmation or another choice.
    private func propose(_ keys: [MenuKeyEquivalent], for command: ShortcutCommand) {
        switch bindings.set(keys, for: command) {
        case .available: cancelPrompt()
        case .conflict(let ids):
            var effects = ShortcutRegistry.commands.filter { ids.contains($0.id) }.map { other in
                let name = ShortcutCatalog.title(other)
                let kept = bindings.remainingKeys(for: other, moving: keys).filter { !other.alternates.contains($0) }
                return kept.isEmpty ? L10n.shortcutsClashMessage(command: name)
                    : L10n.shortcutsClashRemaining(command: name, keys: ShortcutCatalog.keyLabels(kept))
            }
            if !bindings.keys(for: command).isEmpty || bindings.pointerGesture(for: command) != nil {
                let current = ShortcutCatalog.assignment(for: command, bindings: bindings).current
                effects.append(L10n.shortcutsClashReplaces(keys: current))
            }
            prompt = .move(command, keys, effects.joined(separator: "\n"))
        case .reserved:
            prompt = .invalid(command.id, Self.reservationReason(for: keys))
        case .modifierRequired:
            prompt = .invalid(command.id, L10n.shortcutsModifierRequired())
        }
    }

    /// Explains which existing behavior owns the rejected key.
    private static func reservationReason(for keys: [MenuKeyEquivalent]) -> String {
        if keys.contains(ComposerShortcuts.unsupportedSnippetKey) { return L10n.shortcutsReservedSnippet() }
        if keys.contains(where: { key in ReservedShortcuts.all.contains { $0.shortcut == key } }) {
            return L10n.shortcutsReserved()
        }
        return L10n.shortcutsReservedTextEditing()
    }

    /// A choice that needs an explicit confirmation or explanation.
    private enum Prompt {
        /// Restore every default.
        case restore(Int)
        /// Transfer the proposed combination and explain what the previous commands keep.
        case move(ShortcutCommand, [MenuKeyEquivalent], String)
        /// Explain why a combination cannot be used.
        case invalid(String, String)

        /// The command whose row shows the prompt, when it applies to one row.
        var commandID: String? {
            switch self {
            case .restore: nil
            case .move(let command, _, _): command.id
            case .invalid(let id, _): id
            }
        }

        /// The confirmation or explanation heading.
        var title: String {
            switch self {
            case .restore: return L10n.shortcutsRestoreTitle()
            case .move(let command, let keys, _):
                let visible = keys.count == 1 ? keys : keys.filter { !command.alternates.contains($0) }
                return L10n.shortcutsClashTitle(keys: ShortcutCatalog.keyLabels(visible), command: ShortcutCatalog.title(command))
            case .invalid: return L10n.shortcutsInvalidTitle()
            }
        }

        /// The consequence or reason shown before the action.
        var message: String {
            switch self {
            case .restore(let count):
                count == 1 ? L10n.shortcutsRestoreOneMessage() : L10n.shortcutsRestoreMessage(count: count)
            case .move(_, _, let effects): effects
            case .invalid(_, let message): message
            }
        }
    }
}
