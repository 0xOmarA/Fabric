package import AppKit
internal import FabricRichText

extension ComposerTextView {
    /// The configurable default for a native contextual command, when the composer would use it.
    func contextualShortcut(for key: ComposerKey) -> ShortcutCommand? {
        switch key {
        case .returnKey(.plain) where keyContext().popup == .hidden: ComposerShortcuts.send
        case .returnKey(.shift), .returnKey(.option): ComposerShortcuts.newLine
        case .returnKey(.command): ComposerShortcuts.sendWithCommand
        case .up where keyContext().popup == .hidden && string.isEmpty: ComposerShortcuts.editLast
        default: nil
        }
    }

    /// Routes a current composer key to the same formatting method the toolbar uses.
    override package func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, holdsFocus, !hasMarkedText() else {
            return super.performKeyEquivalent(with: event)
        }
        if applyDraftShortcut(event) { return true }
        if let command = ComposerShortcuts.editingCommands.first(where: {
            shortcutBindings.keys(for: $0).contains { !$0.modifiers.isEmpty && $0.matches(event) }
        }) {
            if canPerformComposerShortcut(command) {
                performComposerShortcut(command)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// Only the formatting and paste commands already accepted for a draft
    /// can be replayed into an interrupted message. Never dispatch a send.
    func applyDraftShortcut(_ event: NSEvent) -> Bool {
        if let format = ComposerFormat.allCases.first(where: {
            shortcutBindings.keys(for: ComposerShortcuts.command(for: $0)).contains { $0.matches(event) }
        }) {
            if isEditable {
                applyFormat(format, sender: self)
            }
            return true
        }
        if shortcutBindings.keys(for: WindowShortcuts.paste).contains(where: { $0.matches(event) }) {
            paste(nil)
            return true
        }
        if shortcutBindings.keys(for: WindowShortcuts.pasteAndMatchStyle).contains(where: { $0.matches(event) }) {
            pasteAsPlainText(nil)
            return true
        }
        return false
    }

    /// Whether this editing command applies to the current contents and caret.
    package func canPerformComposerShortcut(_ command: ShortcutCommand) -> Bool {
        guard holdsFocus, isEditable, !hasMarkedText() else {
            return false
        }
        switch command.id {
        case ComposerShortcuts.applyMarkdown.id: return !markdownRuns.isEmpty
        case ComposerShortcuts.editLast.id: return string.isEmpty && keyContext().popup == .hidden
        case ComposerShortcuts.cancelEdit.id:
            return (actions as? ComposerController)?.isEditing == true
        case ComposerShortcuts.cancelReply.id:
            return keyContext().reply == .replyingOrEditing && (actions as? ComposerController)?.isEditing != true
        case ComposerShortcuts.indent.id: return ComposerKeyRules.action(for: .tab, in: keyContext()) == .indentItem
        case ComposerShortcuts.outdent.id: return ComposerKeyRules.action(for: .backtab, in: keyContext()) == .outdentItem
        case ComposerShortcuts.previousSuggestion.id, ComposerShortcuts.nextSuggestion.id, ComposerShortcuts.acceptSuggestion.id,
             ComposerShortcuts.dismissSuggestions.id: return keyContext().popup == .visible
        default: return true
        }
    }

    /// A custom line-break shortcut always edits. The default chord can also mean Send.
    var newLineAction: ComposerKeyAction {
        let setting: ReturnKeySetting = shortcutBindings.hasOverride(for: ComposerShortcuts.newLine) ? .returnSends : returnSetting
        return ComposerKeyRules.action(for: .returnKey(.shift), in: keyContext(returnSetting: setting))
    }

    /// Runs a menu or shortcut action on this same composer.
    package func performComposerShortcut(_ command: ShortcutCommand) {
        guard canPerformComposerShortcut(command) else {
            return
        }
        switch command.id {
        case ComposerShortcuts.selectUp.id: moveUpAndModifySelection(nil)
        case ComposerShortcuts.selectDown.id: moveDownAndModifySelection(nil)
        case ComposerShortcuts.send.id, ComposerShortcuts.sendWithCommand.id: performKeyAction(.send)
        case ComposerShortcuts.newLine.id: performKeyAction(newLineAction)
        case ComposerShortcuts.editLast.id: performKeyAction(.editLastMessage)
        case ComposerShortcuts.applyMarkdown.id: applyDraftMarkdown()
        case ComposerShortcuts.cancelEdit.id, ComposerShortcuts.cancelReply.id: performKeyAction(.cancelReplyOrEdit)
        case ComposerShortcuts.indent.id: indentItems()
        case ComposerShortcuts.outdent.id: outdentItems()
        case ComposerShortcuts.previousSuggestion.id: performKeyAction(.popup(.previous))
        case ComposerShortcuts.nextSuggestion.id: performKeyAction(.popup(.next))
        case ComposerShortcuts.acceptSuggestion.id: performKeyAction(.popup(.accept))
        case ComposerShortcuts.dismissSuggestions.id: performKeyAction(.popup(.dismiss))
        default: break
        }
    }

    /// Plain runs in the selection or draft. The surrounding styles, attachments and block structure stay in place.
    private var markdownRuns: [ComposerRun] {
        guard let storage else { return [] }
        let selection = selectedRange()
        let range = selection.length > 0 ? selection : NSRange(location: 0, length: storage.length)
        return ComposerRuns.runs(of: storage, in: range).filter {
            $0.attachment == .none && $0.format.styles.isEmpty && $0.format.link == nil && $0.paragraph == nil
        }
    }

    /// Interprets existing Markdown using the same subset as Paste as Formatted Markdown.
    private func applyDraftMarkdown() {
        let selection = selectedRange()
        let runs = markdownRuns
        let edits = runs.compactMap { run in markdownReplacement(for: run).map { (run.range, $0) } }
        guard !edits.isEmpty else { return }
        asUserEdit {
            for (range, rendered) in edits.reversed() {
                replace(range, with: rendered)
            }
            if selection.length > 0 {
                let delta = edits.reduce(0) { $0 + $1.1.length - $1.0.length }
                setSelectedRange(NSRange(location: selection.location, length: selection.length + delta))
            } else {
                setSelectedRange(NSRange(location: (string as NSString).length, length: 0))
            }
        }
    }

    /// Formats a plain run. A block marker needs a complete line, since a partial run can sit beside rich text.
    private func markdownReplacement(for run: ComposerRun) -> NSAttributedString? {
        let text = run.text
        let document = MarkdownShortcuts.document(typing: text, settings: .standard)
        let literal = MarkdownShortcuts.document(typing: text, settings: .off)
        guard document != literal else { return nil }

        let start = paragraphRange(at: run.range.location)
        let end = NSMaxRange(run.range)
        let last = paragraphRange(at: end)
        let wholeLines = start.location == run.range.location && (end == last.location || end == NSMaxRange(last))
        guard wholeLines || document.blocks.allSatisfy({ block in
            if case .paragraph = block { return true }
            return false
        }) else { return nil }

        let formatted = NSMutableAttributedString(string: String(text.prefix(while: { $0 == "\n" })), attributes: typography.plainAttributes)
        formatted.append(ComposerSerializer.attributedString(from: document, typography: typography))
        let trailingLines = text.reversed().prefix(while: { $0 == "\n" })
        formatted.append(typography.text(String(trailingLines)))
        return formatted
    }
}
