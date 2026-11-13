internal import AppKit
internal import FabricCore
internal import FabricPresentation
internal import FabricRichText
internal import os

/// Sending, restoring and drafts (ES 1.8.6 rules 8 and 9, C54).
///
/// The text exists at every instant in the composer, in the model's in-memory submission awaiting its inbox commit,
/// or in a power-safe inbox row: the composer clears only when the model holds the document, and a failed commit
/// puts it back.
extension ComposerController {
    /// Sends what the composer shows: the attachment chips go to the host, which sends each as a file in the composer's
    /// placement (the thread, or the reply being written), and the text is cleared at once and handed to the model; a
    /// send still being recorded keeps the text and the chips where they are. An attachment-only send ends a reply or a
    /// thread started for one send, as a text send does.
    package func send() {
        guard case .editing = model.phase, !textView.hasMarkedText() else {
            return
        }
        guard model.room != nil else {
            startConversation()
            return
        }
        let document = textView.document
        guard !endUnchangedEdit(document) else {
            return
        }
        let attached = sendAttachments()
        guard !document.blocks.isEmpty else {
            if attached {
                model.finishAttachmentSend()
                onSent?()
            } else if isEditing {
                // Slack asks whether to delete a message whose edit was emptied; the edit's owner asks.
                emptiedEdit()
            }
            return
        }
        clearForSend()
        submit(document) { model in await model.send(document) }
    }

    /// Hands the attachment chips to the host with the composer's placement and removes them from the composer; whether
    /// there were any.
    private func sendAttachments() -> Bool {
        let sent = takeAttachments()
        guard !sent.isEmpty else {
            return false
        }
        host?.composer(self, sendAttachments: sent, placement: model.placement)
        return true
    }

    /// Waits until every send has its outcome (tests and the quit path wait on this real signal), or until the waiting
    /// task is cancelled: a send whose outcome never comes then leaves a cancelled waiter free to go on (CR-W13-152).
    package func sendsSettled() async {
        guard sendsInFlight > 0 else {
            return
        }
        await TrackedContinuation.wait(endingOnCancelWith: ()) { (resumer: TrackedResumer<Void, Never>) in
            settleWaiters.append(resumer)
        }
    }

    /// Puts the saved draft into an empty composer; a composer the user already typed into, or one with marked text,
    /// keeps what it has (draft restore is suspended during a composition, C103).
    package func restoreDraft() async {
        guard let draftKey else {
            return
        }
        let read: DraftRead
        do {
            read = try await drafts.draft(for: draftKey)
        } catch {
            Log.ui.error("draft not read: \(cases: error)")
            return
        }
        guard case .saved(let document) = read, textView.string.isEmpty, !textView.hasMarkedText() else {
            return
        }
        textView.setDocument(document)
        stateChanged()
    }

    /// Saves the draft 2 s after this change unless another change follows (ES 1.8.6 rule 8).
    func scheduleDraftSave() {
        draftSaver.changed(on: tasks) { [weak self] in
            await self?.saveDraft()
        }
    }

    /// Saves the composer's document as the draft (2 s after the last change).
    func saveDraft() async {
        guard let draftKey, !textView.hasMarkedText() else {
            return
        }
        let document = textView.document
        do {
            try await drafts.save(document, for: draftKey)
        } catch {
            Log.ui.error("draft not saved: \(cases: error)")
        }
    }

    /// Puts back a document that waited for the input method's composition to end.
    func applyPendingRestore() {
        guard case .document(let document) = pendingRestore, !textView.hasMarkedText() else {
            return
        }
        pendingRestore = .none
        restore(document)
    }

    /// Empties the composer for a send: no pending draft save, no notice, typing stopped.
    private func clearForSend() {
        draftSaver.cancel()
        autocomplete.dismiss()
        setNotice(nil)
        textView.clear()
        deliver(signals.ended(at: time.continuousNow))
        stateChanged()
    }

    /// Runs `operation` on the model as one tracked send and handles its outcome; `document` is what the user wrote.
    /// A recorded send, or a room command handed to the host, deletes the draft before the send counts as settled.
    private func submit(_ document: RichDocument, _ operation: @escaping @MainActor (ComposerModel) async -> ComposerOutcome) {
        sendsInFlight += 1
        let model = self.model
        tasks.spawn { [weak self] in
            let outcome = await operation(model)
            guard let self else {
                return
            }
            if case .usedUp = Self.draftFate(after: outcome) {
                await self.deleteDraft()
            }
            self.handle(outcome, written: document)
            self.stateChanged()
            self.sendSettled()
        }
    }

    /// Deletes the draft of a sent message.
    private func deleteDraft() async {
        guard let draftKey else {
            return
        }
        do {
            try await drafts.delete(draftKey)
        } catch {
            Log.ui.error("sent draft not deleted: \(cases: error)")
        }
    }

    /// One send finished.
    private func sendSettled() {
        sendsInFlight -= 1
        guard sendsInFlight == 0 else {
            return
        }
        let waiters = settleWaiters
        settleWaiters.removeAll()
        waiters.forEach { $0.resume(returning: ()) }
    }

    /// What becomes of the saved draft after `outcome`: a recorded send and a room command the host carries out used up
    /// what the user wrote, so its draft would otherwise bring the sent text or the command back when the room opens again;
    /// every other outcome puts the text back into the composer, whose draft stays.
    private static func draftFate(after outcome: ComposerOutcome) -> DraftFate {
        switch outcome {
        case .sent: .usedUp
        case .action(.invalidArgument): .kept
        case .action: .usedUp
        case .restored, .refused, .needsFullAccount, .confirmSendAsText, .busy: .kept
        }
    }

    /// What follows a send.
    private func handle(_ outcome: ComposerOutcome, written: RichDocument) {
        switch outcome {
        case .sent:
            onSent?()
        case .restored(let document, let failure):
            restore(document)
            setNotice(.sendFailed(failure))
        case .action(.invalidArgument(let name)):
            restore(written)
            setNotice(.invalidCommand(name))
        case .action(let action):
            host?.composer(self, perform: action)
        case .refused(let refusal):
            restore(written)
            setNotice(.commandRefused(refusal))
        case .needsFullAccount(let action):
            restore(written)
            host?.composer(self, needsFullAccountFor: action)
        case .confirmSendAsText(let name):
            restore(written)
            prompts?.composerAsksToSendUnknownCommand(name) { [weak self] answer in
                guard let self, case .confirmed = answer else {
                    return
                }
                self.sendAsText()
            }
        case .busy:
            restore(written)
        }
    }

    /// New Message's send before its conversation exists (DESIGN.md 3.17.1): the text as the conversation's first
    /// message and the attachment chips go to the starter, which creates the conversation (or finds the one that came
    /// to exist meanwhile) only now. Until it answers the composer is empty and a second send waits; when the
    /// conversation could not be started, the text and the chips come back and the notice says why.
    private func startConversation() {
        guard let starter, !startingConversation else {
            return
        }
        let document = textView.document
        let message = model.firstMessage(of: document)
        guard message != nil || !attachments.isEmpty else {
            return
        }
        let chips = takeAttachments()
        startingConversation = true
        clearForSend()
        sendsInFlight += 1
        tasks.spawn { [weak self] in
            let start = await starter.start(with: message, attachments: chips)
            guard let self else {
                return
            }
            self.startingConversation = false
            switch start {
            case .started:
                self.onSent?()
            case .notRecorded(let failure):
                self.putBack(document, chips)
                self.setNotice(.sendFailed(failure))
            case .notStarted(let sentence):
                self.putBack(document, chips)
                self.setNotice(.conversationNotStarted(sentence))
            }
            self.stateChanged()
            self.sendSettled()
        }
    }

    /// Puts back what a conversation that could not be started took: the text, before anything typed since, and the
    /// chips.
    private func putBack(_ document: RichDocument, _ chips: [ComposerAttachment]) {
        if !document.blocks.isEmpty {
            restore(document)
        }
        if !chips.isEmpty {
            attach(chips)
        }
    }

    /// Sends the composer's text as typed, the user having confirmed an unknown command is text.
    private func sendAsText() {
        let document = textView.document
        guard !document.blocks.isEmpty, !textView.hasMarkedText() else {
            return
        }
        clearForSend()
        submit(document) { model in await model.sendAsText(document) }
    }

    /// Puts `document` back: into an empty composer as it was, before anything typed since, and after a composition
    /// ends when text is marked. The text view does not report a document the controller sets, so the restored text
    /// schedules its draft save here: the send cancelled the pending save, and without one the text would be lost
    /// on a crash or quit.
    private func restore(_ document: RichDocument) {
        guard !textView.hasMarkedText() else {
            pendingRestore = .document(document)
            return
        }
        let typedSince = textView.document
        textView.setDocument(RichDocument(blocks: document.blocks + typedSince.blocks))
        scheduleDraftSave()
        stateChanged()
    }
}

/// What becomes of a composer's saved draft after a send.
nonisolated private enum DraftFate {
    /// The text was sent or carried out as a command: the draft is deleted.
    case usedUp
    /// The text is back in the composer: the draft stays.
    case kept
}
