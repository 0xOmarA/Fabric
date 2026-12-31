internal import AppKit
package import FabricCore
package import FabricPresentation
package import FabricRichText
internal import FabricSync
package import Foundation
internal import os

/// Sending, restoring and drafts (ES 1.8.6 rules 8 and 9, C54).
///
/// The text exists at every instant in the composer, in the model's in-memory submission awaiting its inbox commit,
/// or in a power-safe inbox row: the composer clears only when the model holds the document, and a failed commit
/// puts it back. A sent message's text stays in the box until the list draws its row, and goes in that frame, as
/// Slack's does: it is never on screen twice, nor nowhere.
extension ComposerController {
    /// Sends what the composer shows: the attachment chips go to the host, which sends each as a file in the composer's
    /// placement (the thread, or the reply being written), and the text is cleared at once and handed to the model. An
    /// attachment-only send ends a reply or a thread started for one send, as a text send does.
    ///
    /// A press while an earlier send is still being prepared or recorded is a send like any other: what the box holds
    /// now (its text, its chips and the reply or thread it belongs to) is taken and the box clears at once, and that send
    /// waits behind the one in progress and goes as soon as it is recorded, in the order pressed. Nothing typed after
    /// the press joins it. A press while an input method is composing does nothing: Return commits the composition
    /// first (`ComposerKeyRules`), and Send commits it before it calls this. An edit in place is saved once: its text
    /// stays in the box, read-only, while the save is recorded and after (`holdForSave()`), and a press then does
    /// nothing more.
    package func send() {
        guard !textView.hasMarkedText(), !draftSendCheckPending, !needsDraftReview, !holdsSave, heldSend == nil else {
            return
        }
        if let needsRecipient {
            needsRecipient()
            return
        }
        guard requireCurrentFiles(), !attachments.contains(where: \.needsFile), attachmentDraftIsSendable() else { return }
        if pollDraft != nil {
            recentTextSend = nil
            sendPoll()
            return
        }
        guard model.room != nil else {
            if startingConversation {
                // The conversation is being started: this press waits for it, as a press waits for a send in progress.
                queue(textView.document)
            } else {
                startConversation()
            }
            return
        }
        let written = textView.document
        if !written.blocks.isEmpty || !attachments.isEmpty {
            recentTextSend = nil
        }
        guard !endUnchangedEdit(written) else {
            return
        }
        guard !model.mode.awaitsRecording else {
            setNotice(.editWaitingForRecording)
            return
        }
        guard case .editing = model.phase, queuedSends.isEmpty, sendsInFlight == 0 else {
            // An edit in place saves once; a second press while it is saved has nothing more to save.
            if !isEditing {
                queue(written)
            }
            return
        }
        let mode = model.mode
        lastSentMode = mode
        guard !written.blocks.isEmpty else {
            if sendAttachments() {
                model.finishAttachmentSend()
                onSent?()
            } else if isEditing {
                // Slack asks whether to delete a message whose edit was emptied; the edit's owner asks.
                emptiedEdit()
            }
            return
        }
        let submission: RichDocument
        if isEditing, let editSource {
            guard let preserved = editSource.revision(textView.attributedString(), as: written) else {
                setNotice(.editFormattingUnavailable)
                return
            }
            submission = preserved
        } else {
            submission = written
        }
        let occurrences = activityOccurrences(mode)
        let fileNames = selectedFiles?.names ?? []
        if !attachments.isEmpty {
            // Keep the files with this text until it has been recorded. An especially small
            // upload must not overtake a reply whose fallback is still being read.
            queuedSends.append(QueuedComposerSend(document: RichDocument(blocks: []), attachments: takeAttachments(forSend: true), mode: mode))
        }
        let hold: Int?
        if isEditing {
            holdForSave()
            hold = nil
        } else {
            hold = holdForSend()
        }
        let source = suggestionSource
        submit(submission, holding: hold, files: fileNames) { model, shown in
            await model.send(await Self.linkingTypedRooms(submission, from: source), in: mode, activityOccurrences: occurrences, shown: shown)
        }
    }

    /// Takes what the box holds as a send that waits behind the one in progress, and clears the box as a send does.
    private func queue(_ document: RichDocument) {
        let attachments = takeAttachments(forSend: true)
        guard !document.blocks.isEmpty || !attachments.isEmpty else {
            return
        }
        let mode = model.mode == lastSentMode && model.mode != model.restingMode ? model.restingMode : model.mode
        lastSentMode = mode
        let occurrences = activityOccurrences(mode)
        // A press while an earlier send is recorded keeps its text in the box until its own row is drawn.
        // A large file can take longer than a frame to stage. Keep the editor available while it does.
        let hold = !document.blocks.isEmpty && model.room != nil && heldSend == nil && recordingTransactions.isEmpty ? holdForSend() : nil
        queuedSends.append(QueuedComposerSend(document: document, attachments: attachments, mode: mode, activityOccurrences: occurrences, hold: hold))
        if startingConversation { pendingFirstSend?(textView.string, attachments) }
        if !document.blocks.isEmpty, hold == nil {
            clearForSend()
        }
        stateChanged()
    }

    /// Keep each queued message together. Record its text before its files and all its files before
    /// the next message. A host that stages a batch asynchronously takes a turn via `recordingFiles(_:on:)`.
    private func sendNextQueued() {
        while sendsInFlight == 0, case .editing = model.phase, !queuedSends.isEmpty {
            let next = queuedSends.removeFirst()
            if next.document.blocks.isEmpty {
                if !next.attachments.isEmpty {
                    host?.composer(self, sendAttachments: next.attachments, placement: next.mode.placement ?? model.restingMode.placement ?? .main)
                }
                continue
            }
            if !next.attachments.isEmpty {
                // The failure path restores the chips along with the text if recording fails.
                queuedSends.insert(QueuedComposerSend(document: RichDocument(blocks: []), attachments: next.attachments, mode: next.mode), at: 0)
            }
            let source = suggestionSource
            let files = next.attachments.map { ComposerChipContent(attachment: $0, size: { _ in nil }).name }
            submit(next.document, holding: next.hold, files: files) { model, shown in
                await model.send(
                    await Self.linkingTypedRooms(next.document, from: source), in: next.mode,
                    activityOccurrences: next.activityOccurrences, shown: shown)
            }
        }
    }

    /// The host calls the returned closure once its local recording attempt ends, including on
    /// failure. Only this composer waits, and it never waits for the network upload.
    package func recordingFiles(_ transactions: [TransactionId], on timeline: TimelineModel? = nil) -> @MainActor () -> Void {
        sendsInFlight += 1
        recordingTransactions.formUnion(transactions)
        stateChanged()
        return { [self, weak timeline] in
            if let timeline, let first = transactions.first, queuedSends.allSatisfy({ $0.attachments.isEmpty }) {
                (observer as? ComposerSurfaceView)?.fileRecorded(first, on: timeline)
            }
            recordingTransactions.subtract(transactions)
            sendSettled()
            stateChanged()
        }
    }

    /// `document` with each typed `#name` of a joined room linked to it, as Slack links a typed channel name.
    nonisolated static func linkingTypedRooms(_ document: RichDocument, from source: any AutocompleteSource) async -> RichDocument {
        let names = TypedRoomLinks.names(in: document)
        guard !names.isEmpty else { return document }
        let rooms = await source.typedRooms(named: names)
        return rooms.isEmpty ? document : TypedRoomLinks.linked(document) { rooms[$0] }
    }

    /// Hands the attachment chips to the host with the composer's placement and removes them from the composer; whether
    /// there were any.
    private func sendAttachments() -> Bool {
        let sent = takeAttachments(forSend: true)
        guard !sent.isEmpty else {
            return false
        }
        if let draftKey, draftRestored {
            draftSaver.cancel()
            draftChanged = false
            savedEditingPosition = nil
            holdRemainder(for: draftKey)
        }
        host?.composer(self, sendAttachments: sent, placement: model.placement)
        stateChanged()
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
    /// keeps what it has (draft restore is suspended during a composition, C103). A draft whose send began is put back only
    /// when the account never recorded that send. A read that lands after the person
    /// changed the text puts nothing back, even when the text is empty again because they sent it.
    package func restoreDraft() async {
        defer { noteDraftRestored() }
        guard let draftKey else {
            return
        }
        if let previousWriter {
            await previousWriter.sendsSettled()
            self.previousWriter = nil
            // A recorded quick message can give the file selection back after
            // this editor was built. Only accept the same in-memory selection.
            if !changedByPerson, attachmentsRevision == 0, attachments.isEmpty,
               let earlier = previousWriter.earlierMessage, let keeper = drafts as? DraftKeeper,
               let files = keeper.files(for: earlier, in: draftKey), keeper.files(for: draftKey) === files {
                resumeFiles(files, names: files.names)
            }
        }
        let saved: PositionedDraftRead
        do {
            saved = try await drafts.draft(for: draftKey)
        } catch {
            Log.ui.error("draft not read: \(cases: error)")
            showDraftRecovery(.draftReadUnavailable)
            return
        }
        let document: RichDocument
        let unsaved: Bool
        switch saved.read {
        case .none:
            showDraftRecovery(nil, protectsDraft: false)
            return
        case .saved(let saved): (document, unsaved) = (saved, false)
        case .unsaved(let held): (document, unsaved) = (held, true)
        case .sending(let sending, let transaction):
            // A kill came between the send's record and the draft's deletion: the text comes back only when the account
            // never recorded that send, so Return cannot send it twice; while the account cannot say, it stays unshown.
            if !changedByPerson, textView.string.isEmpty, !textView.hasMarkedText() {
                showDraftRecovery(.draftCheckingSend, protectsDraft: true)
            }
            switch await sent.sentState(of: transaction, in: draftKey.room) {
            case .recorded:
                Log.ui.notice("a draft whose text was already sent is deleted")
                if !changedByPerson {
                    earlierMessage = saved.position?.earlier
                    await deleteDraft()
                }
                showDraftRecovery(nil, protectsDraft: false)
                return
            case .notRecorded: (document, unsaved) = (sending, false)
            case .unknown:
                if draftSendCheckPending { showDraftRecovery(.draftSendUnresolved) }
                return
            }
        }
        let users = MentionExtractor.mentions(in: document).users
        let handles: Set<UserId> = users.isEmpty ? [] : await distinguishMentions(users)
        restore(document, position: saved.position, unsaved: unsaved, handles: handles)
    }

    /// Resume the displayed draft in the click's frame, before the next key arrives.
    /// A previous send must still go through restoreDraft's transaction check.
    @discardableResult
    package func restorePreparedDraft(_ opening: DraftKeeper.Opening? = nil, mentionHandles: [UserId: Bool] = [:]) -> Bool {
        guard !draftRestored, previousWriter == nil, let draftKey, let keeper = drafts as? DraftKeeper,
            let listed = opening.flatMap({ keeper.current($0, for: draftKey) }) ?? keeper.listedDraft(for: draftKey) else { return false }
        let document: RichDocument
        let unsaved: Bool
        switch listed.read {
        case .saved(let saved): (document, unsaved) = (saved, false)
        case .unsaved(let held): (document, unsaved) = (held, true)
        case .sending, .none: return false
        }
        // A newer draft might have arrived during the local name lookup. Only
        // use the answer if every mention in the current text was checked.
        let users = MentionExtractor.mentions(in: document).users
        guard users.allSatisfy({ mentionHandles[$0] != nil }) else { return false }
        let handles = Set(users.filter { mentionHandles[$0] == true })
        restore(document, position: listed.position, unsaved: unsaved, handles: handles)
        noteDraftRestored()
        return true
    }

    /// Restores text and selection only if typing or input composition has not already begun.
    private func restore(_ document: RichDocument, position: DraftEditingPosition?, unsaved: Bool, handles: Set<UserId> = []) {
        showDraftRecovery(nil, protectsDraft: false)
        guard !changedByPerson, textView.string.isEmpty, !textView.hasMarkedText() else {
            return
        }
        if let poll = position?.poll { pollDraft = poll }
        pendingAnswer = position?.answer
        textView.setDocument(document, handles: handles, position: position)
        if let position { restoreFileNames(position.fileNames) }
        savedEditingPosition = position
        earlierMessage = position?.earlier
        needsDraftReview = position?.needsReview == true
        if unsaved {
            draftNotSaved()
        }
        stateChanged()
    }

    /// Marks the first draft read ended, in the turn its document (if any) went in.
    private func noteDraftRestored() {
        guard !draftRestored else { return }
        draftRestored = true
        if separateReplyOnRestore { prepareForReply() }
        draftRestoredChanged()
    }

    /// Starts a local recovery without giving an unresolved draft another send or save path.
    func retryDraftRead() {
        guard notice?.offersDraftRetry == true else { return }
        showDraftRecovery(.draftReading)
        tasks.spawn { [weak self] in await self?.restoreDraft() }
    }

    /// Updates just the draft recovery message, leaving unrelated composer errors in place.
    private func showDraftRecovery(_ recovery: ComposerNotice?, protectsDraft: Bool? = nil) {
        if let protectsDraft, draftSendCheckPending != protectsDraft {
            draftSendCheckPending = protectsDraft
            textView.isEditable = !protectsDraft
        }
        guard notice == nil || notice?.isDraftRecovery == true else {
            stateChanged()
            return
        }
        if recovery != notice { setNotice(recovery) }
    }

    /// Puts `text`, a notification's Reply that could not be recorded, into the box after the conversation's draft
    /// (read first, so the draft is never replaced), saves it as the draft, and says it was not sent.
    package func keepUnsentReply(_ text: UserText) async -> Bool {
        await restoreDraft()
        guard !draftSendCheckPending, notice != .draftReadUnavailable else { return false }
        let reply = RichDocument(blocks: [.paragraph([.text(text.revealForDisplay())])])
        textView.setDocument(RichDocument(blocks: textView.document.blocks + reply.blocks))
        scheduleDraftSave()
        setNotice(.replyNotSent)
        return true
    }

    /// Only an actual draft in the field can resume automatically on a return.
    /// A disappearing send or a note held above the field has no text to continue.
    package var hasActiveDraft: Bool {
        draftRestored && !draftSendCheckPending && heldSend == nil && sendsInFlight == 0 &&
            (!textView.string.isEmpty || !attachments.isEmpty || pollDraft != nil)
    }

    /// An untouched, separate reply is intentionally empty. Its earlier message
    /// still owns the stored draft until the writer changes something.
    package var keepsDraftAside: Bool {
        (separateReplyOnRestore || earlierMessage != nil) && textView.string.isEmpty && attachments.isEmpty && pollDraft == nil
    }

    /// Activity and search keep the keyboard while showing a conversation.
    /// Offer a fresh reply before the first click or keystroke inside it.
    package func prepareForReply() {
        separateReplyOnRestore = !draftRestored
        guard draftRestored, !changedByPerson, !draftChanged, model.mode == model.restingMode,
              !textView.hasMarkedText(), !draftSendCheckPending, notice?.isDraftRecovery != true else { return }
        beginSeparateMessage()
    }

    /// The same rule applies before and after the first keystroke arrives.
    /// If a note or its files cannot be set aside, protect them from both
    /// replacement and submission until the writer reviews the draft.
    func beginSeparateMessage() {
        guard !textView.string.isEmpty || !attachments.isEmpty || pollForDraft != nil else { return }
        if setDraftAside(whenOpening: true) { return }
        needsDraftReview = true
        pendingAnswer = nil
        let end = NSRange(location: textView.string.utf16.count, length: 0)
        textView.setSelectedRange(end)
        // Position the editor without publishing a typing signal or changing
        // a saved message on a visit that only reads the conversation.
        if end.location > 0, !textView.string.hasSuffix("\n") {
            textView.editingAsComposer { textView.insertText("\n", replacementRange: end) }
        }
        stateChanged()
    }

    func approveDraft() {
        guard needsDraftReview else { return }
        needsDraftReview = false
        scheduleDraftSave()
        stateChanged()
        window?.makeFirstResponder(textView)
    }

    /// Availability during layout must not serialize the document or its selection.
    var canSetDraftAside: Bool {
        earlierMessage == nil && canSeparateMessage
    }

    var canChangeDraft: Bool {
        draftKey?.thread == .main && model.mode == model.restingMode && draftRestored && !draftSendCheckPending &&
            !textView.hasMarkedText() && !startingPoll && !holdsSave && !needsDraftReview &&
            notice == nil && sendsInFlight == 0 && heldSend == nil
    }

    private var canSeparateMessage: Bool {
        canChangeDraft && (!textView.string.isEmpty || !attachments.isEmpty || pollForDraft != nil)
    }

    /// Switch drafts in place. Never insert the old text into this message or carry its
    /// attachments, poll answers or undo history across the switch.
    @discardableResult
    func chooseDraft(_ index: Int, from shown: EarlierMessage, focus: Bool = true) -> Bool {
        guard canChangeDraft, let draftKey, earlierMessage == shown, let picked = shown.entry(at: index) else { return false }
        let keeper = drafts as? DraftKeeper
        var rest = shown.removing(index)
        if canSeparateMessage {
            guard attachments.isEmpty || selectedFiles != nil && keeper?.files(for: draftKey) === selectedFiles else { return false }
            let position = draftPosition?.keeping(rest)
            guard let waiting = EarlierMessage(textView.document, position: position) else {
                setNotice(.draftTooLongToSetAside)
                return false
            }
            rest = waiting
        }
        let files = keeper?.chooseFiles(at: index, from: shown, settingAside: selectedFiles, in: rest, for: draftKey)
        _ = takeAttachments()
        earlierMessage = rest
        recentTextSend = nil
        pollDraft = picked.position?.poll
        pendingAnswer = picked.position?.answer
        textView.setDocument(picked.document, position: picked.position)
        resumeFiles(files, names: picked.position?.fileNames ?? [])
        textView.undoManager?.removeAllActions()
        stateChanged()
        if focus, let window, window.makeFirstResponder(textView) {
            _ = resumePollAnswer(in: window)
        }
        draftChanged = true
        keepDraftNow()
        return true
    }

    /// A covered editor can show either the newest message or an empty reply
    /// above all of them. Validate the original card before delivering any typing.
    func chooseCard(_ draft: DraftListing, at offset: Int) -> Bool {
        guard draft.key == draftKey else { return false }
        if let pending = restingMessages(matching: draft) {
            return chooseDraft(offset, from: pending, focus: false)
        }
        guard isShowingReply(draft), earlierMessage == draft.position?.earlier else { return false }
        if offset == 0 { return true }
        guard let earlierMessage else { return false }
        return chooseDraft(offset - 1, from: earlierMessage, focus: false)
    }

    private func restingMessages(matching draft: DraftListing) -> EarlierMessage? {
        guard let earlierMessage, textView.string.isEmpty, pollDraft == nil, attachments.isEmpty,
              let first = earlierMessage.read(), first.document == draft.document,
              first.position?.earlier == draft.position?.earlier, first.position?.poll == draft.poll,
              (first.position?.fileNames ?? []) == draft.fileNames else { return nil }
        return earlierMessage
    }

    @discardableResult
    func setDraftAside(whenOpening: Bool = false) -> Bool {
        guard canSeparateMessage, whenOpening || earlierMessage == nil,
            let previous = EarlierMessage(textView.document, position: draftPosition) else { return false }
        if let draftKey, let keeper = drafts as? DraftKeeper, !keeper.keepEarlierFiles(previous, for: draftKey) { return false }
        earlierMessage = previous
        _ = takeAttachments()
        pollDraft = nil
        pendingAnswer = nil
        textView.clear()
        if whenOpening, !draftChanged, !changedByPerson, let draftKey {
            // This is still the saved message until the person starts a new
            // one. A glance at a DM must not move it up in Drafts & sent.
            (drafts as? DraftKeeper)?.reinstateFiles(for: previous, in: draftKey)
        } else {
            draftChanged = true
            keepDraftNow()
        }
        stateChanged()
        return true
    }

    func joinEarlierMessage() {
        guard let earlierMessage, !textView.hasMarkedText(), pollDraft == nil,
              sendsInFlight == 0, heldSend == nil else { return }
        if earlierHasExtras {
            guard textView.string.isEmpty, attachments.isEmpty else { return }
            chooseDraft(0, from: earlierMessage)
            return
        }
        guard let previous = earlierMessage.read() else { return }
        textView.asUndoGroup {
            if textView.string.isEmpty {
                textView.setDocument(previous.document, position: previous.position)
            } else if !textView.prependDraft(previous.document, position: previous.position) {
                return
            }
            // Refresh Send and the draft menu with the text we just restored.
            setEarlierMessage(nil)
        }
        window?.makeFirstResponder(textView)
    }

    /// Undoing the insertion puts the note back on the shelf as well as
    /// restoring the text being written. Redo removes that same note.
    private func setEarlierMessage(_ value: EarlierMessage?) {
        let prior = earlierMessage
        textView.undoManager?.registerUndo(withTarget: self) { editor in editor.setEarlierMessage(prior) }
        earlierMessage = value
        scheduleDraftSave()
        stateChanged()
    }

    private func holdRemainder(for key: TimelineKey) {
        let previous = earlierMessage?.read()
        if let earlierMessage { (drafts as? DraftKeeper)?.reinstateFiles(for: earlierMessage, in: key) }
        drafts.hold(previous?.document ?? .empty, position: previous?.position, for: key, retryingOn: time)
    }

    private var draftPosition: DraftEditingPosition? {
        // A detached editor no longer knows its viewport. A file reminder's default
        // selection must never replace the one we saved while the editor was visible.
        let position = textView.draftEditingPosition ?? (draftChanged ? textView.draftCopyPosition : savedEditingPosition)
        var saved = DraftEditingPosition.including(selectedFiles?.names ?? [], poll: pollForDraft, in: position)
        if saved?.poll != nil {
            saved?.answer = (observer as? ComposerSurfaceView)?.installedPoll?.editingAnswer ?? pendingAnswer
        }
        saved = earlierMessage?.appending(to: saved) ?? saved?.keeping(nil)
        if needsDraftReview && saved == nil { saved = textView.draftCopyPosition }
        saved?.needsReview = needsDraftReview
        return saved
    }

    /// Saves the draft 2 s after this change unless another change follows (ES 1.8.6 rule 8).
    func scheduleDraftSave() {
        if let earlierMessage, let draftKey, !textView.string.isEmpty {
            (drafts as? DraftKeeper)?.writingSeparately(from: earlierMessage, in: draftKey)
        }
        draftChanged = true
        draftSaver.changed(on: tasks) { [weak self] in
            await self?.saveDraft()
        }
    }

    /// Saves the composer's document as the draft (2 s after the last change). A save that fails is said in the notice
    /// row and handed to the drafts to be tried again with the newest text; the notice goes once it is saved.
    func saveDraft() async {
        guard let draftKey, !textView.hasMarkedText(), !draftSendCheckPending else {
            return
        }
        let document = textView.document
        if document.blocks.isEmpty, pollForDraft == nil, attachments.isEmpty, earlierMessage != nil {
            holdRemainder(for: draftKey)
            draftChanged = false
            return
        }
        do {
            let position = draftPosition
            try await drafts.save(document, position: position, for: draftKey)
            savedEditingPosition = position
            draftChanged = textView.document != document || position?.poll != pollForDraft ||
                (position?.fileNames ?? []) != (selectedFiles?.names ?? [])
        } catch {
            Log.ui.error("draft not saved: \(cases: error)")
            drafts.hold(textView.document, position: draftPosition, for: draftKey, retryingOn: time)
            draftNotSaved()
        }
    }

    /// Hands the text to the drafts now, the pending 2 s save dropped: the composer is about to be let go (another
    /// conversation shown, the thread card closed, the window or the account gone), and a save still waiting would go
    /// with it. Nothing is handed when nothing changed since the draft was read or saved, so a composer let go before
    /// its draft was even read never empties it. Text in an input method's composition goes as it stands.
    package func keepDraftNow() {
        guard let draftKey, !draftSendCheckPending else {
            draftSaver.cancel()
            return
        }
        // The old text is only on screen to meet its outgoing row. When leaving
        // there will be no frame to meet. Release any typing behind Return now.
        while let hold = heldSend { endSendHold(hold, clearing: true) }
        draftSaver.cancel()
        if sendsInFlight > 0 {
            handingOffSend = true
            return
        }
        // The room saves its selection before detaching the editor. Deinit can run after the
        // surface belongs to another room, when this editor can no longer report a poll answer.
        if needsDraftReview, !draftChanged, !changedByPerson { return }
        guard draftChanged || textView.enclosingScrollView != nil else { return }
        let position = draftPosition
        guard draftChanged || ((!textView.string.isEmpty || pollForDraft != nil) && position != nil && position != savedEditingPosition) else {
            return
        }
        draftChanged = false
        savedEditingPosition = position
        if textView.string.isEmpty, pollForDraft == nil, attachments.isEmpty, earlierMessage != nil {
            holdRemainder(for: draftKey)
        } else {
            drafts.hold(textView.document, position: position, for: draftKey, retryingOn: time)
        }
    }

    /// The draft could not be saved: the notice row says so until the drafts report it saved.
    private func draftNotSaved() {
        setNotice(.draftNotSaved)
        guard let draftKey else {
            return
        }
        drafts.whenSaved(draftKey) { [weak self] in
            if self?.notice == .draftNotSaved {
                self?.setNotice(nil)
            }
        }
    }

    /// Puts back a document that waited for the input method's composition to end.
    func applyPendingRestore() {
        guard case .document(let document, let handles) = pendingRestore, !textView.hasMarkedText() else {
            return
        }
        pendingRestore = .none
        restore(document, handles: handles)
    }

    /// Takes the box's text for a send that leaves it in the box until its row is drawn (`endSendHold`): no pending
    /// draft save, no notice, typing stopped, and the keys pressed meanwhile held for the empty box. Returns the hold.
    private func holdForSend() -> Int {
        draftSaver.cancel()
        draftChanged = false
        autocomplete.dismiss()
        sendHolds &+= 1
        heldSend = sendHolds
        textView.holdKeys()
        deliver(signals.ended(at: time.continuousNow))
        // Clearing the notice also publishes the state. Do it after the complete send is held.
        setNotice(nil)
        return sendHolds
    }

    /// Ends `hold`: the box empties when its send's row was drawn or recorded (`clearing`), or keeps its text for a send
    /// that was not; the keys held meanwhile are typed then.
    private func endSendHold(_ hold: Int, clearing: Bool) {
        guard heldSend == hold else {
            return
        }
        heldSend = nil
        if clearing {
            textView.clear()
            stateChanged()
        }
        textView.typeHeldKeys()
    }

    /// After an inactive card hands over the editor, a pending read or newer
    /// selection must never allow an action on a different draft.
    func isShowingReply(_ draft: DraftListing) -> Bool {
        draftKey == draft.key && model.mode == model.restingMode && !draftSendCheckPending &&
            (draftRestored || draft.document.blocks.isEmpty) && !textView.hasMarkedText() &&
            textView.document == draft.document && pollDraft == draft.poll && attachments == draft.attachments
    }

    /// A confirmed discard on Drafts & sent also empties the covered editor.
    /// Never touch input made since the card was read or a send in progress.
    package func discardIfShowing(_ draft: DraftListing, offsets: IndexSet = [0]) {
        guard draft.key == draftKey, !draftChanged, !textView.hasMarkedText(), !draftSendCheckPending,
            !holdsSave, heldSend == nil, !isEditing, !startingPoll else { return }
        if let pending = restingMessages(matching: draft) {
            earlierMessage = pending.removing(offsets)
            textView.undoManager?.removeAllActions()
            stateChanged()
            return
        }
        guard pollDraft == draft.poll, textView.document == draft.document, earlierMessage == draft.position?.earlier,
              needsDraftReview == draft.needsReview || (needsDraftReview && !changedByPerson) else { return }
        earlierMessage = earlierMessage?.removing(IndexSet(offsets.compactMap { $0 == 0 ? nil : $0 - 1 }))
        if !offsets.contains(0) {
            textView.undoManager?.removeAllActions()
            savedEditingPosition = draftPosition
            stateChanged()
            return
        }
        needsDraftReview = false
        _ = takeAttachments()
        pollDraft = nil
        clearForSend()
    }

    /// Empties the composer for a send: no pending draft save, no notice, typing stopped.
    func clearForSend() {
        draftSaver.cancel()
        pendingAnswer = nil
        draftChanged = false
        autocomplete.dismiss()
        setNotice(nil)
        textView.clear()
        deliver(signals.ended(at: time.continuousNow))
        stateChanged()
    }

    /// An edit's save: as `clearForSend()`, but the text stays in the box, read-only, so the edit goes on showing what it
    /// saves, never an empty box, until the message's row shows it (Slack's edit closes onto the saved message). A save
    /// that is not recorded lets the box take typing again, its text as it was (`releaseHeldSave()`).
    private func holdForSave() {
        draftSaver.cancel()
        draftChanged = false
        autocomplete.dismiss()
        setNotice(nil)
        editableBeforeSave = textView.isEditable
        textView.isEditable = false
        deliver(signals.ended(at: time.continuousNow))
        stateChanged()
    }

    /// A save that was not recorded: the box, which kept its text, takes typing again.
    private func releaseHeldSave() {
        guard let editable = editableBeforeSave else {
            return
        }
        editableBeforeSave = nil
        textView.isEditable = editable
    }

    /// Runs `operation` on the model as one tracked send and handles its outcome; `document` is what the user wrote.
    /// A recorded send, or a room command handed to the host, deletes the draft before the send counts as settled.
    private func submit(
        _ document: RichDocument, holding hold: Int? = nil, files: [String] = [],
        _ operation: @escaping @MainActor (ComposerModel, (@MainActor () -> Void)?) async -> ComposerOutcome
    ) {
        sendsInFlight += 1
        var shown: (@MainActor () -> Void)?
        if let hold {
            shown = { [weak self] in self?.endSendHold(hold, clearing: true) }
        }
        let model = self.model
        let key = draftKey
        let drafts = self.drafts
        let earlier = earlierMessage
        // Before the send reaches the inbox, the draft holds `document` with the send's transaction (sends go one at a
        // time, so this send's mark is the one set last).
        model.beforeSubmitting = { transaction in
            guard let key else {
                return
            }
            do {
                let position = DraftEditingPosition.including(files)
                try await drafts.markSending(document, position: earlier?.appending(to: position) ?? position, as: transaction, for: key)
            } catch {
                Log.ui.error("a draft's send could not be marked: \(cases: error)")
            }
        }
        // Keep the composer through local recording. Switching rooms during a send must
        // not discard the queued files or the next Return.
        tasks.spawn { [self] in
            let outcome = await operation(model, shown)
            let recorded = Self.draftFate(after: outcome) == .usedUp
            if recorded {
                await self.deleteDraft()
            }
            // A send that was not recorded takes the sends waiting behind it back into the box with it, in order, so
            // none is lost and none goes before it.
            let waiting = recorded ? [] : self.queuedSends
            if !recorded {
                self.queuedSends = []
            }
            self.handle(outcome, written: document, waiting: waiting, hold: hold)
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
            if let earlierMessage, let previous = earlierMessage.read() {
                (drafts as? DraftKeeper)?.reinstateFiles(for: earlierMessage, in: draftKey)
                try await drafts.save(previous.document, position: previous.position, for: draftKey)
            } else {
                try await drafts.delete(draftKey)
            }
        } catch {
            if earlierMessage != nil { holdRemainder(for: draftKey) }
            Log.ui.error("sent draft not deleted: \(cases: error)")
        }
    }

    /// One send finished.
    private func sendSettled() {
        sendsInFlight -= 1
        // Start the next queued message before waking waiters. New Message hands its own
        // waiting presses to the conversation once it exists.
        if model.room != nil, sendsInFlight == 0 { sendNextQueued() }
        guard sendsInFlight == 0 else {
            return
        }
        if handingOffSend {
            handingOffSend = false
            keepDraftNow()
            guard sendsInFlight == 0 else { return }
        }
        let waiters = settleWaiters
        settleWaiters.removeAll()
        waiters.forEach { $0.resume(returning: ()) }
    }

    /// Whether `outcome` is a recorded send.
    private static func isSent(_ outcome: ComposerOutcome) -> Bool {
        if case .sent = outcome { true } else { false }
    }

    /// What becomes of the saved draft after `outcome`: a recorded send and a room command the host carries out used up
    /// what the user wrote, so its draft would otherwise bring the sent text or the command back when the room opens again;
    /// every other outcome puts the text back into the composer, whose draft stays.
    private static func draftFate(after outcome: ComposerOutcome) -> DraftFate {
        switch outcome {
        case .sent: .usedUp
        case .action(.invalidArgument): .kept
        case .action: .usedUp
        case .restored, .editTooLarge, .refused, .needsFullAccount, .confirmSendAsText, .busy: .kept
        }
    }

    /// What follows a send; a send that was not recorded is put back with `waiting`, the sends pressed after it, behind
    /// it in the box and their chips back in the chip band. An edit's box kept its text through the save: it stays as it
    /// is and takes typing again.
    private func handle(_ outcome: ComposerOutcome, written: RichDocument, waiting: [QueuedComposerSend] = [], hold: Int? = nil) {
        // A waiting send whose text the box still holds is put back with the others, before anything typed since.
        let heldWaiting = waiting.first { $0.hold != nil && $0.hold == heldSend }?.hold
        let behind = waiting.flatMap(\.document.blocks)
        let restore: (RichDocument) -> Void = { [weak self] document in
            guard let self else {
                return
            }
            if self.holdsSave {
                self.releaseHeldSave()
            } else if let hold, self.heldSend == hold, !self.textView.holdsInput {
                // The box never let the text go and nothing came meanwhile: it takes typing again as it is.
                self.endSendHold(hold, clearing: false)
            } else {
                if let held = heldWaiting ?? hold { self.endSendHold(held, clearing: true) }
                self.restore(RichDocument(blocks: document.blocks + behind))
            }
            let chips = waiting.flatMap(\.attachments)
            if !chips.isEmpty {
                self.attach(chips, recordingUndo: false)
            }
        }
        switch outcome {
        case .sent(let transaction):
            if let hold, heldSend == hold {
                // Recorded before its row was drawn: the row comes in a frame or two; a list that is not drawing gets a
                // moment, then the box empties anyway.
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500)) { [weak self] in
                    self?.endSendHold(hold, clearing: true)
                }
            }
            if !isEditing, !written.blocks.isEmpty {
                recentTextSend = RecentTextSend(transaction: transaction, document: written, deadline: time.continuousNow.advanced(by: .seconds(15)))
            }
            onSent?()
        case .restored(let document, let failure):
            restore(document)
            setNotice(.sendFailed(failure))
        case .editTooLarge:
            restore(written)
            setNotice(.editTooLarge)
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
        if let hold, heldSend == hold, !Self.isSent(outcome) {
            // A room command the host carries out used the text up; any other outcome put it back above.
            endSendHold(hold, clearing: Self.draftFate(after: outcome) == .usedUp)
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
        let files = attachments
        starter.confirmCreation { [weak self, weak starter] in
            guard let self, let starter, self.starter === starter, !self.startingConversation,
                  self.attachments == files, self.textView.document == document else { return }
            self.submitFirstConversation(using: starter, document: document, message: message)
        }
    }

    /// Clears the draft and submits the first send once its creation was confirmed.
    private func submitFirstConversation(using starter: any ConversationStarting, document: RichDocument, message: FirstMessage?) {
        let chips = takeAttachments()
        startingConversation = true
        pendingFirstSend?(textView.string, chips)
        clearForSend()
        sendsInFlight += 1
        tasks.spawn { [weak self] in
            let start = await starter.start(with: message, attachments: chips)
            guard let self else {
                return
            }
            self.startingConversation = false
            self.pendingFirstSend?(nil, [])
            switch start {
            case .started:
                self.onSent?()
            case .cancelled:
                self.putBack(document, chips, waiting: self.takeWaitingSends())
            case .notRecorded(let failure):
                self.putBack(document, chips, waiting: self.takeWaitingSends())
                self.setNotice(.sendFailed(failure))
            case .notStarted(let sentence):
                self.putBack(document, chips, waiting: self.takeWaitingSends())
                self.setNotice(.conversationNotStarted(sentence))
            }
            self.stateChanged()
            self.sendSettled()
        }
    }

    /// Puts back what a conversation that could not be started took: the text, before anything typed since, and the
    /// chips; then the sends pressed while it was being started, in order, each text after the one before.
    private func putBack(_ document: RichDocument, _ chips: [ComposerAttachment], waiting: [QueuedComposerSend] = []) {
        let text = RichDocument(blocks: document.blocks + waiting.flatMap(\.document.blocks))
        let allChips = chips + waiting.flatMap(\.attachments)
        if !text.blocks.isEmpty {
            restore(text)
        }
        if !allChips.isEmpty {
            attach(allChips, recordingUndo: false)
        }
    }

    /// A queued send that needs attention after leaving New Message goes before the draft still in the field.
    package func recoverQueuedText(_ document: RichDocument, waiting: [QueuedComposerSend]) {
        putBack(document, [], waiting: waiting)
    }

    /// The user left New Message before it had a room key. Keep the unsent follow-up in the room it now belongs to.
    package func keepFollowUp(for key: TimelineKey, in keeper: DraftKeeper) {
        guard startingConversation, draftKey == nil else { return }
        let document = textView.document
        if !document.blocks.isEmpty || !attachments.isEmpty {
            let names = attachments.map { ComposerChipContent(attachment: $0, size: { _ in nil }).name }
            keeper.hold(document, position: DraftEditingPosition.including(names, in: textView.draftEditingPosition), for: key, retryingOn: time)
            textView.setDocument(RichDocument(blocks: []))
        }
        if !attachments.isEmpty {
            keeper.keepFiles(takeAttachments(), for: key)
        }
    }

    /// The sends pressed while this composer's send or its conversation's start was in progress and not sent yet,
    /// oldest first; the composer forgets them. New Message's window takes them once the conversation is started and
    /// hands them to the conversation's own composer (`sendWaiting(_:)`).
    package func takeWaitingSends() -> [QueuedComposerSend] {
        let waiting = queuedSends
        queuedSends = []
        return waiting
    }

    /// Sends `sends`, oldest first, after anything this composer is sending or holds already, each in this composer's
    /// resting mode (the conversation's own timeline): New Message's waiting sends, carried into the conversation it
    /// started.
    package func sendWaiting(_ sends: [QueuedComposerSend]) {
        guard !sends.isEmpty else {
            return
        }
        let idle = sendsInFlight == 0 && queuedSends.isEmpty
        queuedSends += sends.map { QueuedComposerSend(document: $0.document, attachments: $0.attachments, mode: model.restingMode) }
        if idle {
            sendNextQueued()
        }
    }

    /// Sends the composer's text as typed, the user having confirmed an unknown command is text.
    private func sendAsText() {
        let document = textView.document
        guard !document.blocks.isEmpty, !textView.hasMarkedText() else {
            return
        }
        let mode = model.mode
        let occurrences = activityOccurrences(mode)
        let hold = holdForSend()
        submit(document, holding: hold) { model, shown in
            await model.sendAsText(document, in: mode, activityOccurrences: occurrences, shown: shown)
        }
    }

    /// Gives back the text of a message that was never sent (a new conversation held for want of a connection, DESIGN
    /// 3.12.3): the saved draft comes in first when the composer is empty, and `document` goes after what the composer
    /// then holds, so neither is lost. Its draft save is scheduled and the surface hears of it, as for a failed send.
    package func giveBack(_ document: RichDocument) async {
        await restoreDraft()
        guard !textView.hasMarkedText() else {
            pendingRestore = .document(document)
            return
        }
        textView.setDocument(RichDocument(blocks: textView.document.blocks + document.blocks))
        scheduleDraftSave()
        stateChanged()
    }

    /// A newly emptied draft can still have real edits to undo. Do not offer
    /// to delete an earlier message while the user is working in this draft.
    package var undoableTextSend: TransactionId? {
        guard let send = recentTextSend, time.continuousNow <= send.deadline, !textView.hasMarkedText(), pollDraft == nil,
            textView.undoManager?.canUndo != true, textView.undoManager?.canRedo != true,
            textView.string.isEmpty, textView.trailingParagraph == nil, attachments.isEmpty, queuedSends.isEmpty, sendsInFlight == 0
        else {
            return nil
        }
        return send.transaction
    }

    /// Restores the original text after its redaction was recorded.
    package func restoreUnsentText(_ transaction: TransactionId) async {
        guard let send = recentTextSend, send.transaction == transaction else { return }
        recentTextSend = nil
        let users = MentionExtractor.mentions(in: send.document).users
        let handles: Set<UserId> = users.isEmpty ? [] : await distinguishMentions(users)
        restore(send.document, handles: handles)
    }

    /// Puts `document` back: into an empty composer as it was, before anything typed since, and after a composition
    /// ends when text is marked. The text view does not report a document the controller sets, so the restored text
    /// schedules its draft save here: the send cancelled the pending save, and without one the text would be lost
    /// on a crash or quit.
    private func restore(_ document: RichDocument, handles: Set<UserId> = []) {
        guard !textView.hasMarkedText() else {
            pendingRestore = .document(document, handles: handles)
            return
        }
        let typedSince = textView.document
        textView.setDocument(RichDocument(blocks: document.blocks + typedSince.blocks), handles: handles)
        scheduleDraftSave()
        stateChanged()
    }
}

/// A locally recorded text message that can still be recalled in its original composer.
struct RecentTextSend {
    /// The transaction identifying the send's row.
    let transaction: TransactionId
    /// The draft to put back after redaction.
    let document: RichDocument
    /// The last instant at which Undo Send may be requested.
    let deadline: ContinuousClock.Instant
}

/// A send pressed while an earlier one of the same composer was still being prepared or recorded, or while its
/// conversation was being started: what the box held at the press, waiting its turn.
package struct QueuedComposerSend: Equatable {
    /// The text.
    package let document: RichDocument
    /// The attachment chips.
    package let attachments: [ComposerAttachment]
    /// The mode it was pressed in (the reply or thread it belongs to).
    package let mode: ComposerMode
    /// The exact Activity notifications selected when Send was pressed.
    let activityOccurrences: Set<String>
    /// The box's hold on its text, while the box still shows it (`ComposerController.holdForSend()`).
    let hold: Int?

    package init(
        document: RichDocument, attachments: [ComposerAttachment], mode: ComposerMode, activityOccurrences: Set<String> = [], hold: Int? = nil
    ) {
        self.document = document
        self.attachments = attachments
        self.mode = mode
        self.activityOccurrences = activityOccurrences
        self.hold = hold
    }
}

/// What becomes of a composer's saved draft after a send.
nonisolated private enum DraftFate: Equatable {
    /// The text was sent or carried out as a command: the draft is deleted.
    case usedUp
    /// The text is back in the composer: the draft stays.
    case kept
}
