internal import AppKit
internal import FabricUI

extension MainWindowController {
    /// Installs the editor and upload handlers for the same commands the menu and Settings use.
    func registerComposerShortcuts(in window: ShellWindow) {
        for command in ComposerShortcuts.editingCommands {
            let jumpLine = { [weak self] in
                command.id == ComposerShortcuts.newLine.id && self?.searchField.writingAfterJump == true
            }
            window.shortcuts.register(command, isInScope: { [weak window] in
                window?.firstResponder is ComposerTextView || jumpLine()
            }, isEnabled: { [weak window] in
                (window?.firstResponder as? ComposerTextView)?.canPerformComposerShortcut(command) == true || jumpLine()
            }, perform: { [weak self, weak window] in
                if jumpLine() { self?.searchField.insertJumpLine(); return }
                (window?.firstResponder as? ComposerTextView)?.performComposerShortcut(command)
            })
        }
        for control in ComposerControlCommand.allCases {
            window.shortcuts.register(control.shortcut, isInScope: { [weak self] in
                self?.focusedComposerControl != nil
            }, isEnabled: { [weak self] in
                self?.focusedComposerControl?.action(for: control) != nil
            }, perform: { [weak self] in
                self?.focusedComposerControl?.action(for: control)?()
            })
        }
        for command in ComposerShortcuts.pickerCommands {
            window.shortcuts.register(command, isInScope: { [weak self] in
                self?.emojiPickerForShortcuts != nil || self?.stickerPicker?.ownsKeyboard == true
            }, isEnabled: { [weak self] in
                self?.pickerAction(for: command) != nil
            }, perform: { [weak self] in
                self?.pickerAction(for: command)?()
            })
        }
        window.shortcuts.register(ComposerShortcuts.upload, isEnabled: { [weak self] in
            self?.attachmentSurface?.canChooseAttachments == true
        }, perform: { [weak self] in
            self?.attachmentSurface?.chooseAttachments()
        })
    }

    /// These cards live over the whole window. Dismiss them before changing their conversation or account.
    /// When search already has the keyboard, pass the original focus back to search for Escape.
    @discardableResult
    func dismissMessagePickers(restoringFocus: Bool = true) -> NSResponder? {
        let emoji = EmojiPickerController.showing(in: window)
        let previous = emoji?.previousResponder ?? stickerPicker?.previousResponder
        emoji?.close(restoringFocus: restoringFocus)
        stickerPicker?.close(restoringFocus: restoringFocus)
        return previous
    }

    /// The open picker from a visible composer or editor.
    private var emojiPickerForShortcuts: EmojiPickerController? {
        let composers = [
            pane.composer, threadCard.composer, pane.inlineEditor?.composer, threadCard.inlineEditor?.composer,
            threadsTab?.replyComposer, threadsPage?.threads.replyComposer,
        ]
        return composers.compactMap { $0?.emojiPicker }.first { $0.isShown }
    }

    /// The active picker's existing action.
    private func pickerAction(for command: ShortcutCommand) -> (() -> Void)? {
        if let picker = emojiPickerForShortcuts { return picker.action(for: command) }
        if let picker = stickerPicker, picker.ownsKeyboard { return picker.action(for: command) }
        return nil
    }

    /// The visible composer surface or inline editor owning the keyboard.
    private var focusedComposerControl: (any ComposerShortcutControl)? {
        var current = window?.firstResponder as? NSView
        if let editor = current as? NSTextView, editor.isFieldEditor, let owner = editor.delegate as? NSView {
            current = owner
        }
        guard let focused = current else { return nil }
        let views: [NSView?] = [
            pane.inlineEditor?.view, threadCard.inlineEditor?.view, threadsTab?.replySurface, threadsPage?.threads.replySurface,
            threadCard.composerSurface, pane.composerSurface,
        ]
        return views.compactMap { $0 }.first { focused.isDescendant(of: $0) } as? any ComposerShortcutControl
    }

    /// Upload from the focused composer or thread, falling back to the conversation's composer.
    private var attachmentSurface: ComposerSurfaceView? {
        guard lockedSlots.state == .active, let window, window.attachedSheet == nil else { return nil }
        if let focused = focusedComposerControl as? ComposerSurfaceView {
            return focused
        }
        if let view = window.firstResponder as? NSView, view.isDescendant(of: threadCard.view), threadCard.composer != nil {
            return threadCard.composerSurface
        }
        return pane.composerSurface
    }
}

/// A visible composer control whose existing action can also be reached by a key.
@MainActor
private protocol ComposerShortcutControl: AnyObject {
    /// The action the control offers here.
    func action(for command: ComposerControlCommand) -> (() -> Void)?
}

/// Supplies the main and thread composer controls to the window.
extension ComposerSurfaceView: ComposerShortcutControl {}
/// Supplies the in-place edit's controls to the window.
extension InlineEditorView: ComposerShortcutControl {}
