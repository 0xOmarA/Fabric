internal import AppKit
package import FabricCore
package import FabricPresentation
internal import FabricSync

/// One message edited in place (DESIGN.md C61), as Slack edits (`message-actions/033`): an edit composer of its own, built from
/// the conversation's (`ComposerController.makeEditor(for:)`), drawn by an `InlineEditorView` in the message's row. The
/// conversation's box stays live and keeps its draft; nothing typed in either reaches the other.
///
/// Return or Save sends the one `m.replace` (an unchanged text sends nothing; the text is never read as a slash
/// command); Escape or Cancel leaves the message as it was. Either way `onEnd` is called once, when the edit composer is
/// back at rest: after the edit was recorded, or at once for a cancel. While the save is recorded the text stays in the
/// box, read-only; a save that fails leaves it there, taking typing again, with the reason under the box. A recorded
/// save ends with `saved` set and the view holding its look, so the host can leave it over the row until the row shows
/// the save (`TimelineViewController.hideInlineEditorOnceSaved()`). Return on an emptied edit asks the host to delete
/// the message (`onDeleteRequested`), as Slack does. A host that takes the editor away for any other reason calls
/// `close()`, which takes the suggestions panel with it.
///
/// ```swift
/// let editor = InlineEditor(message: message, from: composer, formatting: formatting, in: timeline.key)
/// editor.onEnd = { editor.saved ? timeline.hideInlineEditorOnceSaved(then: focusComposer) : timeline.hideInlineEditor() }
/// timeline.showInlineEditor(editor.view, for: message.event)
/// ```
package final class InlineEditor {
    /// The message edited.
    package let message: EditableMessage
    /// The timeline the message shows in: its account, room, and main timeline or thread. An edit kept while that
    /// timeline is not shown comes back only to it, never to another account's (a later sign-in is another account).
    package let timeline: TimelineKey
    /// The edit composer.
    package let composer: ComposerController
    /// Its view.
    package let view: InlineEditorView
    /// Called once when the edit ends, saved or cancelled.
    package var onEnd: @MainActor () -> Void = {}
    /// Called when the view's height changed (the text took or gave back a line).
    package var onHeightChanged: @MainActor () -> Void = {}
    /// Called with the message when Return would send the edit with its text emptied: the host asks whether to delete it.
    package var onDeleteRequested: @MainActor (EventId) -> Void = { _ in }
    /// The conversation's composer, whose host carries out what the edit hands on (a room command, a focus move).
    private weak var origin: ComposerController?
    /// Whether `onEnd` was called.
    private var ended = false
    /// Whether the edit ended with its save recorded: the box still shows the saved text, which its row shows a moment
    /// later.
    package private(set) var saved = false
    /// The relay the edit composer reports to.
    private let relay = InlineEditorRelay()

    /// An edit of `message` of `timeline` beside `origin`, the composer of the conversation or thread that shows it.
    package init(message: EditableMessage, from origin: ComposerController, formatting: ComposerFormattingPreference, in timeline: TimelineKey) {
        self.message = message
        self.timeline = timeline
        self.origin = origin
        composer = origin.makeEditor(for: message)
        view = InlineEditorView(composer: composer, formatting: formatting)
        relay.editor = self
        composer.host = relay
        composer.observer = relay
        view.onSave = { [weak self] in
            self?.save()
        }
        view.onCancel = { [weak self] in
            self?.cancel()
        }
        view.heightChanged = { [weak self] in
            self?.onHeightChanged()
        }
        composer.emptiedEdit = { [weak self] in
            guard let self else {
                return
            }
            self.onDeleteRequested(self.message.event)
        }
    }

    /// Whether the text differs from the message as it was loaded, so taking the editor away would lose what was typed. A
    /// save still being recorded counts (its text stays in the box, and a failure leaves it there to type in again), so
    /// the editor is kept until it is known whether the save landed.
    package var hasChanges: Bool {
        isEditing && composer.textView.document != composer.loadedEdit
    }

    /// Whether the edit composer still edits the message: false once a save was recorded or the edit was cancelled, even
    /// while the editor was kept away from its row.
    package var isEditing: Bool {
        composer.isEditing
    }

    /// The host takes the editor away without a save or a cancel (another edit, another room or thread, the message
    /// removed, the room's composer replaced by a bar): the suggestions panel and the emoji picker go with it, and `onEnd`
    /// is never called.
    package func close() {
        ended = true
        composer.autocomplete.dismiss()
        composer.emojiPicker?.close()
    }

    /// The edit is shown again beside `origin`, the composer its conversation or thread has now (an edit kept while
    /// another room or thread was shown): what it hands on goes there, and it may end again.
    package func reattach(to origin: ComposerController) {
        self.origin = origin
        composer.textView.setTextSize(origin.textView.typography.pointSize)
        composer.window = origin.window
        ended = false
    }

    /// Save: sends the edit as Return does; an unchanged text ends the edit with nothing sent.
    package func save() {
        composer.send()
    }

    /// Cancel: the message stays as it was.
    package func cancel() {
        composer.composerShouldCancelReplyOrEdit(composer.textView)
    }

    /// The edit composer changed: the view redraws, and once the composer is back at rest (the edit recorded, an
    /// unchanged text, or a cancel) the edit ends. A recorded save keeps the view exactly as it is from then on (the
    /// focus moving on dims nothing), since it stays over its row until the row shows the save.
    fileprivate func composerChanged() {
        view.refresh()
        guard !ended, case .editing = composer.model.phase else {
            return
        }
        if case .edit = composer.model.mode {
            return
        }
        ended = true
        saved = composer.holdsSave
        view.holdsLook = saved
        onEnd()
    }

    /// What the edit hands on to the conversation's host.
    fileprivate var originHost: (any ComposerHost)? {
        origin?.host
    }
}

/// The edit composer's host and observer: an edit carries no files, runs no room command and edits nothing further;
/// focus moves and full-account explanations go to the conversation's host.
@MainActor
private final class InlineEditorRelay: ComposerHost, ComposerStateObserving {
    /// The edit.
    weak var editor: InlineEditor?

    /// Up edits nothing further inside an edit.
    func composerLastOwnMessage(_ composer: ComposerController) -> EditableMessageLookup {
        .none
    }

    /// An edit carries out no room command: its text is the message's new text, never a command.
    func composer(_ composer: ComposerController, perform action: SlashAction) {}

    /// Escape with nothing to cancel ends the edit.
    func composerReturnFocus(_ composer: ComposerController) {
        editor?.cancel()
    }

    /// Tab moves along the window's key-view loop.
    func composer(_ composer: ComposerController, moveFocus direction: FocusDirection) {
        editor?.originHost?.composer(composer, moveFocus: direction)
    }

    /// An edit sends no file.
    func composer(_ composer: ComposerController, sendAsFile text: String) {}

    /// An edit holds no chips.
    func composerAttachmentsChanged(_ composer: ComposerController) {}

    /// An edit sends no file.
    func composer(_ composer: ComposerController, sendAttachments attachments: [ComposerAttachment], placement: MessagePlacement) {}

    /// The explanation goes to the conversation's host.
    func composer(_ composer: ComposerController, needsFullAccountFor action: AccountAction) {
        editor?.originHost?.composer(composer, needsFullAccountFor: action)
    }

    /// An edit edits nothing further.
    func composer(_ composer: ComposerController, editInPlace message: EditableMessage) {}

    /// The edit composer changed.
    func composerStateChanged(_ composer: ComposerController) {
        editor?.composerChanged()
    }

    /// The autocomplete panel sits above the edit's box.
    func composerFrameOnScreen() -> NSRect? {
        guard let view = editor?.view, let window = editor?.composer.window, !view.isHiddenOrHasHiddenAncestor else {
            return nil
        }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    /// The edit's first text line on screen while its formatting bar shows.
    func composerTextTopOnScreen() -> CGFloat? {
        guard let view = editor?.view, let window = editor?.composer.window, !view.isHiddenOrHasHiddenAncestor, view.formatting.shown else {
            return nil
        }
        return window.convertToScreen(CGRect(origin: view.convert(CGPoint(x: 0, y: view.textTopInView), to: nil), size: .zero)).minY
    }
}
