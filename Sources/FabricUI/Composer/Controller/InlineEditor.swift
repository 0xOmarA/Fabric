internal import AppKit
internal import FabricPresentation
internal import FabricSync

/// One message edited in place (DESIGN.md C61), as Slack edits (`composer/047`): an edit composer of its own, built from
/// the conversation's (`ComposerController.makeEditor(for:)`), drawn by an `InlineEditorView` in the message's row. The
/// conversation's box stays live and keeps its draft; nothing typed in either reaches the other.
///
/// Return or Save Changes sends the one `m.replace` (an unchanged text sends nothing); Escape or Cancel leaves the
/// message as it was. Either way `onEnd` is called once, when the edit composer is back at rest: after the edit was
/// recorded, or at once for a cancel. A send that fails keeps the editor open with the text back in it.
///
/// ```swift
/// let editor = InlineEditor(message: message, from: composer)
/// editor.onEnd = { timeline.hideInlineEditor(); focusComposer() }
/// timeline.showInlineEditor(editor.view, for: message.event)
/// ```
package final class InlineEditor {
    /// The message edited.
    package let message: EditableMessage
    /// The edit composer.
    package let composer: ComposerController
    /// Its view.
    package let view: InlineEditorView
    /// Called once when the edit ends, saved or cancelled.
    package var onEnd: @MainActor () -> Void = {}
    /// Called when the view's height changed (the text took or gave back a line).
    package var onHeightChanged: @MainActor () -> Void = {}
    /// The conversation's composer, whose host carries out what the edit hands on (a room command, a focus move).
    private weak var origin: ComposerController?
    /// Whether `onEnd` was called.
    private var ended = false
    /// The relay the edit composer reports to.
    private let relay = InlineEditorRelay()

    /// An edit of `message` beside `origin`, the composer of the conversation or thread that shows it.
    package init(message: EditableMessage, from origin: ComposerController, formatting: ComposerFormattingPreference = .shared) {
        self.message = message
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
    }

    /// Save Changes: sends the edit as Return does; an unchanged text ends the edit with nothing sent.
    package func save() {
        composer.send()
    }

    /// Cancel: the message stays as it was.
    package func cancel() {
        composer.composerShouldCancelReplyOrEdit(composer.textView)
    }

    /// The edit composer changed: the view redraws, and once the composer is back at rest (the edit recorded, an
    /// unchanged text, or a cancel) the edit ends.
    fileprivate func composerChanged() {
        view.refresh()
        guard !ended, case .editing = composer.model.phase else {
            return
        }
        if case .edit = composer.model.mode {
            return
        }
        ended = true
        onEnd()
    }

    /// What the edit hands on to the conversation's host.
    fileprivate var originHost: (any ComposerHost)? {
        origin?.host
    }
}

/// The edit composer's host and observer: an edit carries no files and edits nothing further; room commands, focus moves
/// and full-account explanations go to the conversation's host.
@MainActor
private final class InlineEditorRelay: ComposerHost, ComposerStateObserving {
    /// The edit.
    weak var editor: InlineEditor?

    /// Up edits nothing further inside an edit.
    func composerLastOwnMessage(_ composer: ComposerController) -> EditableMessageLookup {
        .none
    }

    /// A room command goes to the conversation's host.
    func composer(_ composer: ComposerController, perform action: SlashAction) {
        editor?.originHost?.composer(composer, perform: action)
    }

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
}
