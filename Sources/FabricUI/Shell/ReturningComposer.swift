internal import AppKit

/// Keys typed just after Go Back or Forward belong to the incoming editor, even while the old room is still on screen.
/// Only the requested draft can take them. A new navigation or a deliberate change of focus abandons the handoff.
@MainActor
package final class ReturningComposer {
    /// The local history step and its precise destination, including the thread root.
    package let navigation: Int
    /// The exact account, room and thread allowed to accept these keystrokes.
    private let draft: DraftKey
    /// Events held in input order until the destination has restored its text and selection.
    private var keys: [NSEvent] = []

    /// Begins before reading the saved position of the conversation.
    package init(navigation: Int, draft: DraftKey) {
        self.navigation = navigation
        self.draft = draft
    }

    /// Keep ordinary typing together. Never submit or edit an unseen draft with a lone Return or Delete.
    func take(_ event: NSEvent, in window: ShellWindow) -> Bool {
        guard !window.isUnderSheet, !window.isComposing, MenuCard.showing(in: window) == nil, MediaViewer.showing(in: window) == nil,
            DeleteMessageModal.showing(in: window) == nil, ForwardMessageModal.showing(in: window) == nil,
            window.firstResponder is ComposerTextView || !(window.firstResponder is any NSTextInputClient),
            event.modifierFlags.intersection([.command, .control]).isEmpty
        else { return false }
        let editing = event.keyCode == 36 || event.keyCode == 76 || event.keyCode == 51
        guard editing || TypingForward.isTyping(event) else { return false }
        if !editing || !keys.isEmpty { keys.append(event) }
        return true
    }

    /// Wait for the original text and caret before appending. The reply editor can appear after the room editor.
    package func resume(in window: ShellWindow, composer: ComposerController?) {
        guard window.returningComposer === self else { return }
        guard let composer, composer.draftKey == draft, window.firstResponder === composer.textView,
            !window.isUnderSheet, !window.isComposing else {
            window.returningComposer = nil
            return
        }
        guard composer.draftRestored else {
            composer.draftRestoredChanged = { [weak self, weak composer, weak window] in
                composer?.draftRestoredChanged = {}
                if let window { self?.resume(in: window, composer: composer) }
            }
            return
        }
        window.returningComposer = nil
        guard composer.notice?.isDraftRecovery != true, composer.textView.isEditable else { return }
        for key in keys {
            guard window.firstResponder === composer.textView, !window.isUnderSheet else { break }
            composer.textView.keyDown(with: key)
        }
    }
}
