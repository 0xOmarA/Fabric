package import FabricCore
package import AppKit

/// Editing keys that can be the first input in a new draft. A lone Return, Delete
/// or movement key must never submit or change an existing draft during a handoff.
enum DraftInputShortcut {
    case paste
    case format

    @MainActor init?(_ event: NSEvent, for view: ComposerTextView) {
        guard event.type == .keyDown, !event.modifierFlags.intersection([.command, .control]).isEmpty else { return nil }
        let bindings = view.shortcutBindings
        if [WindowShortcuts.paste, WindowShortcuts.pasteAndMatchStyle].contains(where: { command in
            bindings.keys(for: command).contains { $0.matches(event) }
        }) {
            self = .paste
        } else if ComposerFormat.allCases.contains(where: { format in
            bindings.keys(for: ComposerShortcuts.command(for: format)).contains { $0.matches(event) }
        }) {
            self = .format
        } else {
            return nil
        }
    }
}

/// Keys typed just after navigation belong to the incoming editor, even while the old room is still on screen.
/// Only the requested draft can take them. A new navigation or a deliberate change of focus abandons the handoff.
@MainActor
package final class ReturningComposer {
    /// A pending history or thread opening owns the input until the editor mounts.
    /// A sidebar selection can already have its editor on screen, with only the draft outstanding.
    package let navigation: Int?
    /// The exact account, room and thread allowed to accept these keystrokes.
    private let draft: TimelineKey?
    /// Never submit a message across an account change before its destination is visible.
    let switchingAccounts: Bool
    /// Events held in input order until the destination has restored its text and selection.
    private var keys: [Input] = []
    /// Activity retains keyboard navigation until the person starts writing.
    package var hasInput: Bool { !keys.isEmpty }

    private enum Input {
        case text(String)
        case typing(NSEvent)
        case shortcut(NSEvent)
        case selectAll
        case mention
        case newLine
    }
    /// A reply editor exists before the thread's rows arrive. Use its own shortcuts and pasteboard.
    private weak var reply: ComposerTextView?
    /// Input intended for this exact edit must never fall through to a new post.
    private let edit: ComposerController?
    private var pasteSource: (name: NSPasteboard.Name, change: Int)?
    private var hasTextInput = false

    /// Begins before reading the conversation or thread.
    package init(
        navigation: Int? = nil, draft: TimelineKey, reply: ComposerTextView? = nil, edit: ComposerController? = nil, following: String = ""
    ) {
        self.navigation = navigation
        self.draft = draft
        switchingAccounts = false
        self.edit = edit
        self.reply = edit?.textView ?? reply
        if !following.isEmpty { keys.append(.text(following)) }
    }

    /// An account with no previous conversation has no draft to receive the keys.
    /// Its opening still needs to protect the outgoing account from Return.
    package init(switchingTo draft: TimelineKey?, navigation: Int, from previous: ComposerTextView?) {
        self.draft = draft
        self.navigation = navigation
        switchingAccounts = true
        edit = nil
        reply = previous
    }

    /// A warm transcript can be ready before the first read of its saved text and selection.
    @discardableResult
    package static func waitForDraft(in composer: ComposerController?) -> NSTextView? {
        guard let composer, !composer.changedByPerson, let draft = composer.draftKey,
            let window = composer.window as? ShellWindow, window.returningComposer == nil, window.firstResponder === composer.textView
        else { return nil }
        if composer.draftRestored {
            guard !window.isUnderSheet, !window.isComposing else { return nil }
            return composer.resumePollAnswer(in: window)
        }
        let pending = ReturningComposer(draft: draft, reply: composer.textView)
        window.returningComposer = pending
        pending.resume(in: window, composer: composer)
        return nil
    }

    /// The @ button may itself be the click that mounted this editor. Its insertion
    /// needs the restored caret, just like any characters typed immediately after it.
    func takeMention(in composer: ComposerController) -> Bool {
        guard reply === composer.textView, composer.draftKey == draft, !composer.draftRestored, !switchingAccounts else { return false }
        keys.append(.mention)
        hasTextInput = true
        return true
    }

    private func canTakeInput(in window: ShellWindow) -> Bool {
        (navigation != nil || window.firstResponder === reply) &&
            !window.isUnderSheet && !window.isComposing && MenuCard.showing(in: window) == nil && MediaViewer.showing(in: window) == nil &&
            DeleteMessageModal.showing(in: window) == nil && ForwardMessageModal.showing(in: window) == nil &&
            (window.firstResponder is ComposerTextView || !(window.firstResponder is any NSTextInputClient))
    }

    /// A paste or a formatting shortcut can reach the outgoing editor through AppKit's menu
    /// dispatch before sendEvent. Keep it in order with the keys on either side.
    func takeShortcut(_ event: NSEvent, in window: ShellWindow) -> Bool {
        if switchingAccounts, event.type == .keyDown, !window.isUnderSheet, !window.isComposing {
            let bindings = reply?.shortcutBindings ?? .shared
            if bindings.keys(for: ComposerShortcuts.newLine).contains(where: { $0.matches(event) }) {
                if hasTextInput, canTakeInput(in: window) { keys.append(.newLine) }
                return true
            }
            if event.keyCode == 36 || event.keyCode == 76 ||
                [ComposerShortcuts.send, ComposerShortcuts.sendWithCommand].contains(where: { command in
                    bindings.keys(for: command).contains { $0.matches(event) }
                }) { return true }
        }
        // Select All normally reaches the menu's responder chain. While a reply is
        // opening that chain still leads to the room draft. Keep the selection with
        // the text that follows it, without authorizing a send or a deletion.
        if event.type == .keyDown, !event.modifierFlags.intersection([.command, .control]).isEmpty,
           (reply?.shortcutBindings ?? .shared).keys(for: WindowShortcuts.selectAll).contains(where: { $0.matches(event) }),
           canTakeInput(in: window) {
            if !switchingAccounts { keys.append(.selectAll) }
            return true
        }
        // On Back the incoming composer may not exist yet. The outgoing field can identify
        // the shortcut and clipboard without performing the action in the wrong room.
        guard let field = reply ?? window.firstResponder as? ComposerTextView,
            let shortcut = DraftInputShortcut(event, for: field), canTakeInput(in: window) else { return false }
        if shortcut == .paste, pasteSource == nil {
            let board = field.pasteboardForReading()
            pasteSource = (board.name, board.changeCount)
            hasTextInput = true
        }
        keys.append(.shortcut(event))
        return true
    }

    /// Keep ordinary typing together. Never submit or edit an unseen draft with a lone Return or Delete.
    func take(_ event: NSEvent, in window: ShellWindow) -> Bool {
        let modified = !event.modifierFlags.intersection([.command, .control]).isEmpty
        if modified || switchingAccounts {
            if takeShortcut(event, in: window) { return true }
            if modified { return false }
        }
        guard canTakeInput(in: window) else { return false }
        let editing = event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 51
        guard editing || TypingForward.isTyping(event) else { return false }
        guard draft != nil else { return true }
        if !editing { hasTextInput = true }
        if hasTextInput { keys.append(.typing(event)) }
        return true
    }

    /// Back can reveal a file query in place of the incoming room editor. Only
    /// its focused field editor may take these keys. Never post them to the room.
    package func resumeFileQuery(in window: ShellWindow, for key: TimelineKey, files: FilesTabViewController?) {
        guard window.returningComposer === self else { return }
        window.returningComposer = nil
        guard draft == key, let files, files.model.room == key.room, !files.view.isHiddenOrHasHiddenAncestor,
            !window.isUnderSheet, !window.isComposing else { return }
        if files.searchField.currentEditor() == nil, !files.resumeEditing(in: window) { return }
        guard let editor = files.searchField.currentEditor() else { return }
        for key in keys {
            guard window.firstResponder === editor else { break }
            if case .typing(let event) = key { editor.keyDown(with: event) }
            if case .selectAll = key { editor.selectAll(nil) }
        }
    }

    /// Wait for the original text and caret before appending. The reply editor can appear after the room editor.
    package func resume(in window: ShellWindow, composer: ComposerController?) {
        guard window.returningComposer === self else { return }
        guard let draft, let origin = composer, let composer = edit ?? composer, composer.draftKey == draft,
            edit == nil || (composer.editOrigin === origin && composer.isEditing),
            window.firstResponder === composer.textView, !window.isUnderSheet, !window.isComposing else {
            window.returningComposer = nil
            return
        }
        // A parked edit is the original text view. It has no saved draft to load.
        guard edit != nil || composer.draftRestored else {
            composer.draftRestoredChanged = { [weak self, weak composer, weak window] in
                composer?.draftRestoredChanged = {}
                if let window { self?.resume(in: window, composer: composer) }
            }
            return
        }
        window.returningComposer = nil
        guard composer.notice?.isDraftRecovery != true, composer.textView.isEditable else { return }
        // Never substitute something copied later for what the person meant to paste.
        if let pasteSource {
            let board = composer.textView.pasteboardForReading()
            guard pasteSource == (board.name, board.changeCount) else { return }
        }
        // Words already typed in the switcher are a new message, never
        // part of an unseen answer to a poll in the destination.
        if case .text? = keys.first, edit == nil { composer.beginSwitcherMessage() }
        let editor = composer.resumePollAnswer(in: window) ?? composer.textView
        for key in keys {
            guard window.firstResponder === editor, !window.isUnderSheet else { break }
            switch key {
            case .text(let words): editor.insertText(words, replacementRange: editor.selectedRange())
            case .typing(let event): editor.keyDown(with: event)
            case .selectAll: editor.selectAll(nil)
            case .mention:
                if editor === composer.textView { composer.insertMentionTrigger() }
            case .shortcut(let event):
                guard editor.performKeyEquivalent(with: event) else { return }
            case .newLine:
                // Resolve list and code-block editing at the restored caret. Never replay a send.
                guard editor === composer.textView else { continue }
                let action = composer.textView.newLineAction
                if action != .send { composer.textView.performKeyAction(action) }
            }
        }
    }
}
