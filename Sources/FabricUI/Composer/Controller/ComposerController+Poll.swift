internal import AppKit
internal import FabricPresentation
package import FabricSync

/// The poll editor (DESIGN.md C44, C57 Add menu › Poll): the composer becomes the editor in the same glass, its text
/// the question; Return or Send starts the poll once there is a question and two choices; the editor's ✕ or Escape
/// cancels it and the composer is the message box again with its text.
extension ComposerController {
    /// Add menu › Poll: the composer becomes the poll editor, its text the question. Nothing happens while an edit is in
    /// place or the conversation does not exist yet (New Message's composer), which has nowhere to start a poll.
    package func beginPoll() {
        guard pollDraft == nil, model.room != nil, !isEditing else {
            return
        }
        replacePoll(with: ComposerPollDraft())
    }

    /// The editor's ✕ or Escape: the poll goes and the composer is the message box again; its text stays.
    package func cancelPoll() {
        guard pollDraft != nil, !startingPoll else {
            return
        }
        replacePoll(with: nil)
    }

    /// Cancelling a poll is a separate edit from typing its question. Keep the options as well as the
    /// answers on the composer's undo stack. A recorded send clears that stack with the question.
    private func replacePoll(with draft: ComposerPollDraft?) {
        guard !startingPoll else { return }
        let previous = pollDraft
        textView.asUndoGroup {
            textView.undoManager?.registerUndo(withTarget: self) { editor in
                editor.replacePoll(with: previous)
            }
            if draft == nil && textView.string.isEmpty && attachments.isEmpty { changeDraftReview(to: false) }
        }
        pollDraft = draft
        if previous == nil, pollForDraft == nil { stateChanged() }
        else { pollChanged() }
        window?.makeFirstResponder(textView)
    }

    /// A choice field's text changed.
    package func setPollChoice(_ index: Int, _ text: String) {
        guard pollDraft != nil, !startingPoll else { return }
        pollDraft?.setChoice(index, text)
        pollChanged()
    }

    package func removePollChoice(_ index: Int) {
        guard pollDraft?.removable(index) == true, !startingPoll else { return }
        pollDraft?.removeChoice(index)
        pollChanged()
    }

    /// An option of the editor's pull-down.
    package func choosePollOption(_ option: ComposerPollOption) {
        guard pollDraft != nil, !startingPoll else { return }
        switch option {
        case .disclosed: pollDraft?.disclosure = .disclosed
        case .undisclosed: pollDraft?.disclosure = .undisclosed
        case .multipleAnswers: pollDraft?.allowsMultiple.toggle()
        }
        pollChanged()
    }

    /// The answer fields have their own native editors. Their changes never pass through the question.
    private func pollChanged() {
        pendingAnswer = nil
        changedByPerson = true
        scheduleDraftSave()
        stateChanged()
    }

    var pollForDraft: ComposerPollDraft? {
        guard let pollDraft, !textView.string.isEmpty || pollDraft.choices.contains(where: { !$0.isEmpty }) else { return nil }
        return pollDraft
    }

    /// The poll the editor would start now: nil until there is a question and two choices.
    package var pollToStart: PollStartDraft? {
        guard let pollDraft, model.capabilities.offers(.poll), !model.roomRefuses(.pollStart) else { return nil }
        let text = textView.string
        let question = text.contains("\u{FFFC}") ? textView.plainText(in: NSRange(location: 0, length: text.utf16.count)) : text
        return pollDraft.start(question: question)
    }

    /// The question owns focus during navigation. Only its own live answer editor may take over.
    func resumePollAnswer(in window: NSWindow) -> NSTextView? {
        guard let answer = pendingAnswer, let poll = pollDraft, window.firstResponder === textView,
              let surface = observer as? ComposerSurfaceView, surface.composer === self else { return nil }
        pendingAnswer = nil
        // The draft read can finish before the first frame containing the choice fields.
        window.layoutIfNeeded()
        guard window.firstResponder === textView, surface.composer === self,
              let row = surface.installedPoll, row.draft == poll else { return nil }
        return row.resume(answer, in: window)
    }

    /// Return or Send in the editor: the poll goes to the observer, which starts it and answers `pollStarted()` or
    /// `pollNotStarted()`; the editor stays until then, so nothing written is lost if it cannot be recorded.
    func sendPoll() {
        guard !startingPoll, let poll = pollToStart, let observer else {
            return
        }
        startingPoll = true
        textView.holdKeys()
        observer.composer(self, startsPoll: poll)
    }

    /// The poll was recorded: the editor closes, its question leaves the composer, and a reply or a thread started for
    /// this one send is over, as after a message.
    package func pollStarted() {
        guard startingPoll else { return }
        startingPoll = false
        pollDraft = nil
        model.finishAttachmentSend()
        changedByPerson = true
        clearForSend()
        // Publish the empty draft before replaying input. The account's draft
        // keeper hides the saved question immediately, even across a room switch.
        draftChanged = true
        keepDraftNow()
        textView.typeHeldKeys()
    }

    /// The poll could not be recorded: the editor stays as it was, for another Send.
    package func pollNotStarted() {
        guard startingPoll else { return }
        // A second Return during recording must not submit a failed poll again.
        textView.typeHeldKeys()
        startingPoll = false
        stateChanged()
    }
}
