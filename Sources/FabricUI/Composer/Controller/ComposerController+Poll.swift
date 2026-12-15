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
        pollDraft = ComposerPollDraft()
        stateChanged()
        window?.makeFirstResponder(textView)
    }

    /// The editor's ✕ or Escape: the poll goes and the composer is the message box again; its text stays.
    package func cancelPoll() {
        guard pollDraft != nil, !startingPoll else {
            return
        }
        pollDraft = nil
        startingPoll = false
        stateChanged()
    }

    /// A choice field's text changed.
    package func setPollChoice(_ index: Int, _ text: String) {
        pollDraft?.setChoice(index, text)
        stateChanged()
    }

    /// A choice's remove button.
    package func removePollChoice(_ index: Int) {
        pollDraft?.removeChoice(index)
        stateChanged()
    }

    /// An option of the editor's pull-down.
    package func choosePollOption(_ option: ComposerPollOption) {
        switch option {
        case .disclosed: pollDraft?.disclosure = .disclosed
        case .undisclosed: pollDraft?.disclosure = .undisclosed
        case .multipleAnswers: pollDraft?.allowsMultiple.toggle()
        }
        stateChanged()
    }

    /// The poll the editor would start now: nil until there is a question and two choices.
    package var pollToStart: PollStartDraft? {
        pollDraft?.start(question: textView.string)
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
