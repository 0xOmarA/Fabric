package import AppKit
package import FabricPresentation
package import FabricRichText
package import FabricCore
package import FabricSync
internal import FabricMedia
internal import FabricPlatform

/// One composer (main, thread or edit; ES 1.8.6): the text view, its model, its draft, its autocomplete and its
/// composing signals, tied together.
///
/// The text view's storage is the message being written; the controller reacts to its committed changes (never
/// while text is marked): autocomplete queries, typing notifications and a draft save 2 s after the last change.
/// Sending serialises the storage, clears the composer at once and hands the document to the model, which keeps it in
/// memory until the power-safe inbox commit returns; on any failure the document comes back into the composer with a
/// notice (C54). Slash commands that are not messages go to the host; an unknown command is sent as text only when
/// the user confirms.
///
/// ```swift
/// let composer = ComposerController(
///     configuration: ComposerConfiguration(
///         model: model, draftKey: key, drafts: drafts, suggestions: index, time: time, presentation: .onScreen))
/// composer.host = roomView
/// composer.prompts = sheets
/// await composer.restoreDraft()
/// ```
package final class ComposerController: NSObject {
    package let textView: ComposerTextView
    /// Whether the conversation lacks `m.room.encryption`, as the placeholder reads it (the surface showing the box sets
    /// it); nil while no surface said.
    package var notEncrypted: Bool?

    /// Whether the conversation is encrypted, as the lines saying pack images are not encrypted read it (DESIGN.md C57,
    /// C58: the same read as the placeholder): the placeholder's when the box is shown, else the room's rules.
    package var conversationEncrypted: Bool {
        switch notEncrypted {
        case .some(let notEncrypted): !notEncrypted
        case .none: model.roomEncryption == .encrypted
        }
    }
    package let model: ComposerModel

    /// Associate a local echo with the timeline that currently holds the editor.
    package func showSends(in timeline: TimelineModel) {
        model.onSubmitting = { [weak timeline] transaction in timeline?.noteBoxSends([transaction]) }
        model.whenEchoDrawn = { [weak timeline] send, drawn in timeline?.whenEchoDrawn(of: send, drawn) ?? false }
        model.onNotRecorded = { [weak timeline] transaction in timeline?.noteBoxSendNotRecorded(transaction) }
    }
    /// The room view hosting the composer.
    package weak var host: (any ComposerHost)?
    /// Asks the user questions.
    package weak var prompts: (any ComposerPrompting)?
    /// Hears composing signals.
    package weak var signalSink: (any ComposingSignalSink)?
    /// New Message's starter, for a composer with no room yet (DESIGN.md 3.17.1): its send hands the first message and
    /// the attachment chips to it instead of to a room.
    package weak var starter: (any ConversationStarting)?
    /// The latest confirmed send while New Message has no transcript. Nil text ends the preview.
    package var pendingFirstSend: ((String?, [ComposerAttachment]) -> Void)?
    /// The initial New Message field can accept text before its destination exists. Return
    /// asks for a recipient instead of sending or handing the text to a directory search.
    package var needsRecipient: (() -> Void)?
    /// Called after a send of this composer went out (New Message closes its pane then and shows the conversation).
    package var onSent: (() -> Void)?
    /// Whether a conversation is being started from this composer: a second send waits for it.
    var startingConversation = false
    /// The surface drawing the composer, told of every change it draws: the text, the mode, the notice, the chips.
    package weak var observer: (any ComposerStateObserving)?
    /// The window the composer is in, which places the autocomplete popup under the caret.
    package weak var window: NSWindow?
    /// The notice shown, if any.
    package private(set) var notice: ComposerNotice?
    /// Whether the first read of the saved draft has ended, whether it put anything back or not (`restoreDraft()`).
    package internal(set) var draftRestored = false
    /// A direct reply can appear alongside Activity while the list still owns the keyboard.
    var separateReplyOnRestore = false
    /// Told once that first read ends.
    package var draftRestoredChanged: @MainActor () -> Void = {}
    /// The originating Add action waits for a one-off location reading.
    package private(set) var isReadingLocation = false
    /// A saved draft stays protected while its previous send could already be recorded.
    var draftSendCheckPending = false
    /// Whether the text changed since the draft was read, saved or sent: only then does letting go of the composer hand
    /// its text to the drafts (`keepDraftNow()`).
    var draftChanged = false
    var savedEditingPosition: DraftEditingPosition?
    var earlierMessage: EarlierMessage? {
        didSet {
            guard oldValue != earlierMessage else { return }
            let previous = earlierMessage?.read()
            earlierQuote = previous.map { ComposerReplyPreview.excerpt($0.document, files: $0.position?.fileNames ?? []) }
            earlierHasExtras = previous?.position?.hasContent == true
        }
    }
    private(set) var earlierQuote: UserText?
    private(set) var earlierHasExtras = false
    var needsDraftReview = false
    /// Called when Return or Save would send an edit whose text was emptied: the edit's owner asks whether to delete the
    /// message, as Slack does, instead of sending an empty replacement.
    package var emptiedEdit: @MainActor () -> Void = {}
    /// The attachment chips waiting to be sent.
    package private(set) var attachments: [ComposerAttachment] = [] {
        didSet { attachmentSelectionChanged() }
    }
    /// Identity of this editor's immutable selection, for reusing its previews across visits.
    private(set) weak var selectedFiles: DraftFiles?
    /// Invalidate the chips even in New Message, where there may be no room to associate with the files yet.
    private func attachmentSelectionChanged() {
        attachmentsRevision &+= 1
        if let draftKey, let keeper = drafts as? DraftKeeper {
            keeper.keepFiles(attachments, for: draftKey)
            selectedFiles = keeper.files(for: draftKey)
        }
    }
    /// Counts every change of `attachments`, so a view rebuilds its chips only when they changed, without comparing
    /// pasted images' bytes on each keystroke.
    package private(set) var attachmentsRevision = 0
    /// The mounted composer supplies the advertised limit check for its current draft.
    package var attachmentDraftIsSendable: () -> Bool = { true }
    /// The poll the poll editor is writing (DESIGN C44), while the composer is the poll editor; the question is the text.
    package internal(set) var pollDraft: ComposerPollDraft?
    var pendingAnswer: DraftEditingPosition.Answer?
    /// Whether a poll this composer started is being recorded, so a second press does not start it twice.
    var startingPoll = false

    /// Which draft this composer keeps; none for New Message's composer before its conversation exists, which keeps its
    /// text only while the pane shows.
    package let draftKey: TimelineKey?
    /// Where drafts are kept.
    let drafts: any DraftStoring
    /// Whether the account recorded a send whose draft outlived it.
    let sent: any SentTransactionReading
    /// The composer's tasks: sends, draft saves and loads, counted in its clock's activity whichever task built the
    /// composer (an edit in place opens from a menu, a click or a key, outside any task of the window): on a manual
    /// clock a send is then work the rest waits for, never a task it cannot see.
    let tasks: ModelTasks
    /// Saves the draft after the last change.
    let draftSaver: DraftSaveScheduler
    let autocomplete: AutocompleteController
    /// The composing signals' rules.
    var signals = ComposingSignals()
    /// The clocks composing signals are measured with.
    let time: TimeSource
    /// Where autocomplete suggestions come from, which an edit in place shares.
    let suggestionSource: any AutocompleteSource
    /// Display-only identifiers used when loading a saved mention.
    package var distinguishMentions: ([UserId]) async -> Set<UserId> = { _ in [] }
    /// Whether the autocomplete popup goes on screen, which an edit in place shares.
    let presentation: SurfacePresentation
    /// Where the window's attention facts come from, which an edit in place shares.
    private let attention: AttentionReading
    /// The emoji picker the box's or the edit's Emoji opened last, while it shows.
    package internal(set) var emojiPicker: EmojiPickerController?
    /// The message as it was loaded for editing, read back from the text view, which an unchanged edit leaves alone.
    private var editOriginal: RichDocument?
    /// The received tree when projecting its formatting into native editor attributes loses information.
    private(set) var editSource: ImportedMessageEdit?

    /// The edited message's text as it was loaded, as the text view reads it; `nil` outside an edit.
    var loadedEdit: RichDocument? {
        editOriginal
    }
    /// The composer's own undo stack.
    private let undo = TypingUndoManager()
    /// Pasteboard change counts already pasted as attachments.
    private var pastedChangeCounts: Set<Int> = []
    /// A document to put back once the input method finishes its composition.
    var pendingRestore: PendingRestore = .none
    /// Whether the person changed this composer's text (typed, pasted, sent and so emptied it): a saved draft whose read
    /// lands after that is not put back (`restoreDraft()`), so a message just sent never comes back as a draft.
    var changedByPerson = false
    /// The edits in place made from this composer that are still alive (`makeEditor(for:)`), whose suggestions go with
    /// this composer's (`dismissSuggestions()`).
    private let editors = NSHashTable<ComposerController>.weakObjects()
    /// Only an in-place editor has an originating draft. Its view can still be
    /// focused while the saved message is waiting to replace the editor.
    weak var editOrigin: ComposerController?
    /// Sends whose inbox write has not returned yet.
    var sendsInFlight = 0
    /// Files still being staged and recorded locally. Uploads continue independently after this.
    var recordingTransactions: Set<TransactionId> = []
    /// Only a send, never a removal, can keep the previous chip row during local preparation.
    private(set) var submittedFilesRevision: Int?

    /// Include files queued behind the caption, even before the first upload exists.
    var preparingFileCount: Int {
        queuedSends.reduce(recordingTransactions.count) { $0 + $1.attachments.count }
    }
    /// Whether the box took typing before an edit's save began, while the save holds the box's text (`holdForSave()`);
    /// `nil` otherwise.
    var editableBeforeSave: Bool?
    /// Whether an edit's save holds the box's text, read-only: while it is recorded, and once it was, until the editor
    /// goes. A save that was not recorded lets the text go back to typing.
    var holdsSave: Bool {
        editableBeforeSave != nil
    }
    /// The number of the send whose text the box still shows, read-only to keys, until its row is drawn
    /// (`holdForSend()`); nil when the box holds no send.
    var heldSend: Int?
    /// This editor left while a submission still owned its stored draft.
    package internal(set) var handingOffSend = false
    /// A rapid return to the same conversation can precede local recording.
    package weak var previousWriter: ComposerController?
    /// Numbers the sends that hold the box, so a late word about an earlier send leaves a later hold alone.
    var sendHolds = 0
    /// Sends the person pressed while an earlier send of this composer was still being prepared or recorded, oldest
    /// first: each holds what the box held at its press and goes once the one before it is recorded.
    var queuedSends: [QueuedComposerSend] = []
    /// The mode of the send last started or queued, which a press made before it is recorded does not repeat: a reply
    /// or a thread started for one send is over once that send is pressed.
    var lastSentMode: ComposerMode?
    /// What Return does instead of sending, for a composer whose text goes out with something else.
    package var sendsInstead: (@MainActor () -> Void)?
    /// The account window supplies the Activity source, if this composer is answering one.
    package var activityOccurrences: (ComposerMode) -> Set<String> = { _ in [] }
    /// The most recent text send this composer recorded, until its recall window closes.
    var recentTextSend: RecentTextSend?
    /// Waiters for every send to settle.
    var settleWaiters: [TrackedResumer<Void, Never>] = []

    /// A composer built from `configuration`.
    package init(configuration: ComposerConfiguration) {
        model = configuration.model
        draftKey = configuration.draftKey
        drafts = configuration.drafts
        if let key = configuration.draftKey, let keeper = configuration.drafts as? DraftKeeper,
            let files = keeper.files(for: key) {
            attachments = files.items
            selectedFiles = files
        }
        sent = configuration.sent
        time = configuration.time
        tasks = ModelTasks(taskActivity: configuration.time.activity)
        suggestionSource = configuration.suggestions
        presentation = configuration.presentation
        attention = configuration.attention
        draftSaver = DraftSaveScheduler(clock: .continuous(of: configuration.time))
        autocomplete = AutocompleteController(
            source: configuration.suggestions, presentation: configuration.presentation, hidesWhileInactive: configuration.attention.hidesSurfacesWhileInactive)
        textView = ComposerTextView(typography: configuration.typography)
        super.init()
        textView.actions = self
        textView.delegate = self
        autocomplete.anchor = { [weak self] in self?.queryStartOnScreen() ?? self?.caretOnScreen() }
        autocomplete.encrypted = { [weak self] in self?.conversationEncrypted ?? false }
        autocomplete.composerFrame = { [weak self] in self?.observer?.composerFrameOnScreen() }
        autocomplete.textTop = { [weak self] in self?.observer?.composerTextTopOnScreen() }
    }

    /// A composer let go with text its drafts do not have yet hands it over on its way out, whichever path let it go; its
    /// field's emote images are released, since AppKit may keep the field longer.
    isolated deinit {
        keepDraftNow()
        textView.releaseEmoteImages()
    }

    /// Starts a reply to `event`, in the main timeline or within the composer's own thread. A reply in any other thread
    /// is refused, so no reply ever starts a thread from an event the thread rule has not checked (`ThreadReplyRule`:
    /// Reply in Thread from the main timeline goes through `beginThread(root:rooting:)`); it returns whether the reply
    /// started.
    @discardableResult
    package func beginReply(to event: EventId, thread: ThreadSelection) -> Bool {
        switch thread {
        case .thread(let root) where model.timeline != .thread(root: root):
            return false
        case .main, .thread:
            model.setMode(.reply(to: event, thread))
            stateChanged()
            return true
        }
    }

    /// Reply in Thread: the next message starts or continues the thread of `root` (`ComposerModel.beginThread`), unless the
    /// thread rule rejects the root; it returns whether the composer is now in the thread.
    @discardableResult
    package func beginThread(root: EventId, rooting: ThreadRooting) -> Bool {
        defer { stateChanged() }
        return model.beginThread(root: root, rooting: rooting)
    }

    /// Loads `message` for editing into this composer: the composer of an edit in place (`makeEditor(for:)`). A
    /// conversation's or thread's composer never edits; it hands the edit to its host (`ComposerHost.composer(_:editInPlace:)`)
    /// and keeps what it holds.
    package func beginEdit(of message: EditableMessage) {
        model.setMode(.edit(message.event, mentions: message.mentions), original: message.original)
        textView.setDocument(message.document)
        // The message as the text view reads it back, so an untouched edit compares equal whatever form the shown
        // revision's document took (formats nested another way, text split into several runs).
        let baseline = textView.document
        editOriginal = baseline
        editSource = ImportedMessageEdit(original: message.document, baseline: baseline, typography: textView.typography)
        stateChanged()
    }

    /// A composer for a comment sent with something else, such as a forwarded message: no room and no draft, this
    /// composer's suggestions, clocks and questions, and Return handed to `sendsInstead`.
    package func makeComment() -> ComposerController {
        let comment = ComposerController(
            configuration: ComposerConfiguration(
                model: model.comment(), draftKey: nil, drafts: UnsavedDrafts(), suggestions: suggestionSource, typography: textView.typography, time: time,
                presentation: presentation, attention: attention))
        comment.prompts = prompts
        comment.window = window
        comment.textView.emoteImages = textView.emoteImages
        comment.configureAvatars(autocomplete.popup.avatars)
        editors.add(comment)
        return comment
    }

    /// The message the text makes, formatted as a send would be; nil while empty.
    package func writtenMessage() -> FirstMessage? {
        model.firstMessage(of: textView.document)
    }

    /// The trigger needs the same boundary after a word, punctuation or another mention.
    package func insertMentionTrigger() {
        window?.makeFirstResponder(textView)
        if (window as? ShellWindow)?.returningComposer?.takeMention(in: self) == true { return }
        let caret = textView.selectedRange().location
        let needsSpace = caret > 0 && !AutocompleteTrigger.isSpace((textView.string as NSString).character(at: caret - 1))
        textView.insertText(needsSpace ? " @" : "@", replacementRange: textView.selectedRange())
    }

    /// A composer that edits `message` in place (DESIGN.md C61, Slack's `message-actions/033`): the same room, timeline,
    /// suggestions, clocks and questions, loaded with the message, and a draft store that keeps nothing, so neither its
    /// keystrokes nor its sent edit touch this composer's text or saved draft.
    package func makeEditor(for message: EditableMessage) -> ComposerController {
        let editor = ComposerController(
            configuration: ComposerConfiguration(
                model: model.editor(of: message.event, mentions: message.mentions), draftKey: draftKey, drafts: UnsavedDrafts(),
                suggestions: suggestionSource, typography: textView.typography, time: time, presentation: presentation, attention: attention))
        editor.prompts = prompts
        editor.window = window
        editor.editOrigin = self
        // The edit draws the message's custom emoji with the images its composer reads (DESIGN.md C57, C61).
        editor.textView.emoteImages = textView.emoteImages
        editor.configureAvatars(autocomplete.popup.avatars)
        editor.beginEdit(of: message)
        editors.add(editor)
        return editor
    }

    var isEditing: Bool {
        if case .edit = model.mode {
            return true
        }
        return false
    }

    /// An edit whose text is the message's as loaded: nothing is sent, and the edit ends as a cancel does (C61).
    func endUnchangedEdit(_ document: RichDocument) -> Bool {
        guard isEditing, let editOriginal, document == editOriginal else {
            return false
        }
        model.cancelReplyOrEdit()
        stateChanged()
        return true
    }

    /// The reply row's ✕: the reply, or the thread Reply in Thread started from the main timeline, ends and the text
    /// stays; a thread composer stays in its thread.
    package func cancelReply() {
        switch model.mode {
        case .reply:
            break
        case .thread where model.mode != model.restingMode:
            break
        case .thread, .new, .edit:
            return
        }
        model.cancelReplyOrEdit()
        stateChanged()
    }

    /// Removes the attachment chip at `index`.
    package func removeAttachment(at index: Int) {
        guard attachments.indices.contains(index) else { return }
        var next = attachments
        next.remove(at: index)
        replaceFiles(next, pastes: [])
    }

    /// Whether the account may attach files here (a guest may not, ES 1.4.7).
    package var mayAttach: Bool {
        model.capabilities.offers(.sendAttachment)
    }

    /// The Add menu's Photos… or Files… for an account that may not upload: the host explains why.
    package func refuseAttachment() {
        host?.composer(self, needsFullAccountFor: .sendAttachment)
    }

    /// Adds files the user chose from the Add menu as chips, as a paste or a drop of them would; an account that may not
    /// upload gets none and the host explains why.
    package func attach(_ chosen: [ComposerAttachment], recordingUndo: Bool = true) {
        guard !chosen.isEmpty else {
            return
        }
        guard model.capabilities.offers(.sendAttachment) else {
            host?.composer(self, needsFullAccountFor: .sendAttachment)
            return
        }
        var next = attachments
        if attachments.contains(where: \.needsFile) {
            // An explicit selection replaces one matching reminder at its original position.
            // Two files with the same name still require two choices.
            for file in chosen {
                let name = ComposerChipContent(attachment: file, size: { _ in nil }).name
                if let index = next.firstIndex(where: { $0.reminder == name }) { next[index] = file }
                else { next.append(file) }
            }
        } else {
            next += chosen
        }
        replaceFiles(next, pastes: pastedChangeCounts, recordingUndo: recordingUndo)
    }

    /// A drop, paste, removal or reattachment is one edit, separate from the
    /// caption. Keep the original selection order and paste eligibility on Redo.
    private func replaceFiles(_ next: [ComposerAttachment], pastes: Set<Int>, recordingUndo: Bool = true) {
        if recordingUndo {
            let previous = attachments
            let previousPastes = pastedChangeCounts
            textView.asUndoGroup {
                undo.registerUndo(withTarget: self) { editor in
                    editor.replaceFiles(previous, pastes: previousPastes)
                }
                if next.isEmpty && textView.string.isEmpty && pollDraft == nil { changeDraftReview(to: false) }
            }
        } else {
            undo.removeAllActions(withTarget: self)
        }
        attachments = next
        pastedChangeCounts = pastes
        keepAttachmentChange()
        host?.composerAttachmentsChanged(self)
        stateChanged()
    }

    /// A file may have been replaced while the person was writing. Keep the
    /// entire draft and require a new choice before sending any of the batch.
    package func requireCurrentFiles() -> Bool {
        guard let checked = ComposerAttachment.markingChanges(in: attachments) else { return true }
        replaceFiles(checked, pastes: [], recordingUndo: false)
        return false
    }

    /// Changing a file updates the selection seen by Drafts immediately. Hand off its
    /// matching caption and names together, without waiting for a typing pause.
    private func keepAttachmentChange() {
        guard draftKey != nil else { return }
        if draftRestored, !textView.hasMarkedText() {
            draftChanged = true
            keepDraftNow()
        } else {
            scheduleDraftSave()
        }
    }

    /// A resumed note recovers only its own selections. On a fresh launch,
    /// names are reminders and must be picked again as for any other draft.
    func resumeEarlierFiles(_ earlier: EarlierMessage, names: [String]) {
        guard let draftKey, !names.isEmpty else { return }
        let files = (drafts as? DraftKeeper)?.files(for: earlier, in: draftKey)
        attachments = files?.names == names ? files?.items ?? [] : names.map(ComposerAttachment.missing)
        host?.composerAttachmentsChanged(self)
    }

    /// A session handoff already has the selected files. After relaunch, restore only the reminders.
    func restoreFileNames(_ names: [String]) {
        guard !names.isEmpty, attachments.isEmpty, attachmentsRevision == 0 else { return }
        attachments = names.map(ComposerAttachment.missing)
    }

    /// The state of a matched conversation before New Message started writing into it.
    /// Only this particular room's editor can give its work back to the recipient pane.
    package struct RecipientDraft {
        fileprivate let key: TimelineKey
        fileprivate let document: RichDocument
        fileprivate let attachments: [ComposerAttachment]
        fileprivate let position: DraftEditingPosition?

        package var isEmpty: Bool { document.blocks.isEmpty && attachments.isEmpty }

        package func matches(_ other: Self) -> Bool {
            key == other.key && document == other.document && attachments == other.attachments
        }
    }

    /// A first message has no timeline or draft-store key yet. Keep only the
    /// committed text, selection and files, never the view or a pending send.
    package struct FirstDraft {
        fileprivate let document: RichDocument
        fileprivate let position: DraftEditingPosition?
        fileprivate let attachments: [ComposerAttachment]

        /// Recovery for an interrupted jump whose recipient was never established.
        package static func unaddressed(_ text: UserText) -> Self {
            let lines = text.revealForDisplay().components(separatedBy: .newlines)
            return Self(document: RichDocument(blocks: lines.map { .paragraph([.text($0)]) }), position: nil, attachments: [])
        }

        /// Never overwrite an unsent, attached or possibly already recorded draft.
        package func keepIfEmpty(in keeper: DraftKeeper, key: TimelineKey, opening: DraftKeeper.Opening, time: TimeSource) -> Bool {
            guard let value = keeper.current(opening, for: key), case .none = value.read, keeper.files(for: key) == nil else { return false }
            keeper.hold(document, position: nil, for: key, retryingOn: time)
            return true
        }
    }

    package var interruptedFirstDraft: FirstDraft? {
        guard model.room == nil, !startingConversation, !holdsSave, heldSend == nil, sendsInFlight == 0,
            queuedSends.isEmpty, model.phase == .editing, !textView.hasMarkedText(),
            !textView.string.isEmpty || !attachments.isEmpty else { return nil }
        return FirstDraft(document: textView.document, position: textView.draftEditingPosition ?? textView.draftCopyPosition, attachments: attachments)
    }

    package func resumeFirstDraft(_ draft: FirstDraft) {
        guard model.room == nil, textView.string.isEmpty, attachments.isEmpty else { return }
        textView.setDocument(draft.document, position: draft.position)
        attach(draft.attachments, recordingUndo: false)
        stateChanged()
    }

    /// Never redirect a pending send, a marked composition or an edit of an existing message.
    package var recipientDraft: RecipientDraft? {
        guard let draftKey, draftRestored, !draftSendCheckPending, notice?.isDraftRecovery != true,
            !textView.hasMarkedText(), !holdsSave, heldSend == nil, sendsInFlight == 0, queuedSends.isEmpty,
            pollDraft == nil, model.phase == .editing, model.mode == model.restingMode else { return nil }
        return RecipientDraft(
            key: draftKey, document: textView.document, attachments: attachments,
            position: textView.draftEditingPosition ?? textView.draftCopyPosition)
    }

    /// A roomless draft follows changes to To. When leaving a matched conversation, the
    /// caller must also return that conversation's original draft to its own editor.
    package func recoverFirstDraft(from previous: ComposerController, restoring original: RecipientDraft? = nil) {
        guard !previous.startingConversation else { return }
        if previous.model.room != nil {
            guard model.room == nil, let original, previous.recipientDraft?.key == original.key else { return }
        }
        let document = previous.textView.document
        if !document.blocks.isEmpty, !textView.string.isEmpty {
            textView.setDocument(RichDocument(blocks: textView.document.blocks + document.blocks))
        } else if !document.blocks.isEmpty {
            textView.setDocument(document, position: previous.textView.draftEditingPosition ?? previous.textView.draftCopyPosition)
        }
        if !previous.attachments.isEmpty { attach(previous.attachments, recordingUndo: false) }
        if !document.blocks.isEmpty {
            if draftKey != nil { scheduleDraftSave() }
            stateChanged()
        }
        if let original {
            previous.clearForSend()
            previous.textView.setDocument(original.document, position: original.position)
            if !previous.attachments.isEmpty || !original.attachments.isEmpty {
                previous.attachments = original.attachments
                previous.host?.composerAttachmentsChanged(previous)
            }
            previous.draftChanged = true
            previous.keepDraftNow()
            previous.stateChanged()
        }
    }

    /// The suggestions the autocomplete popup shows.
    package var suggestions: [AutocompleteSuggestion] {
        autocomplete.suggestions
    }

    /// The autocomplete popup's panel, which never becomes key.
    package var autocompletePanel: NSPanel {
        autocomplete.popup.panel
    }

    /// The autocomplete popup, whose rows tests and renders read.
    package var autocompletePopup: AutocompletePopup {
        autocomplete.popup
    }

    /// Gives the mention picker the account's media and the conversation's local member records.
    package func configureAvatars(_ avatars: (any RoomAvatarImages)?) {
        autocomplete.popup.avatars = avatars
        autocomplete.popup.room = model.room
    }

    /// A recording belongs to the same account and draft as the picker.
    var clip: ComposerClip?

    /// Account departure also closes child editors and cancels pending capture.
    package func dismissSuggestions() {
        clip?.cancelClip()
        autocomplete.dismiss()
        emojiPicker?.close()
        for editor in editors.allObjects {
            editor.dismissSuggestions()
        }
    }

    /// Waits until every autocomplete request has been answered and applied or dropped, or until the waiting task is
    /// cancelled.
    package func autocompleteSettled() async {
        await autocomplete.requestsSettled()
    }

    /// The start of the query the suggestions complete (its "@", ":" or "/"), on screen: the list hangs from there and
    /// stays put while the person types, as Slack's does, rather than following the caret (ledger C-437: it slid 9 pt
    /// sideways between "@" and "@fi").
    private func queryStartOnScreen() -> NSRect? {
        guard let window, let start = autocomplete.query?.range.location, let rect = textView.caretRect(at: start) else {
            return nil
        }
        return window.convertToScreen(textView.convert(rect, to: nil))
    }

    /// The caret's rectangle on screen, below which the autocomplete popup hangs when no query start is known.
    private func caretOnScreen() -> NSRect? {
        guard let window, let caret = textView.caretRect() else {
            return nil
        }
        return window.convertToScreen(textView.convert(caret, to: nil))
    }

    /// Shows or hides the notice.
    func setNotice(_ newNotice: ComposerNotice?) {
        notice = newNotice
        stateChanged()
    }

    /// Shows `notice` for something the window did from this composer's card that did not happen (Forward…'s failures,
    /// DESIGN.md 3.8.5). It goes as every notice does: when the user edits the text or sends.
    package func showNotice(_ notice: ComposerNotice) {
        setNotice(notice)
    }

    /// Starts one reading for this composer, suppressing a duplicate request until it finishes.
    package func beginLocationReading() -> Bool {
        guard !isReadingLocation else { return false }
        isReadingLocation = true
        stateChanged()
        return true
    }

    /// Restores the Add icon after the account receives the location outcome.
    package func finishLocationReading() {
        isReadingLocation = false
        stateChanged()
    }

    /// Clearing the last part of an unreviewed message frees the editor.
    /// Undo must restore its protection in the same step as its content.
    func changeDraftReview(to required: Bool) {
        guard needsDraftReview != required else { return }
        let previous = needsDraftReview
        undo.registerUndo(withTarget: self) { editor in
            editor.changeDraftReview(to: previous)
            editor.stateChanged()
        }
        needsDraftReview = required
    }

    /// Tells the surface the composer changed.
    func stateChanged() {
        observer?.composerStateChanged(self)
    }

    /// Delivers composing signals for the room.
    func deliver(_ signals: [ComposingSignal]) {
        guard let room = model.room else {
            return
        }
        for signal in signals {
            signalSink?.deliver(signal, in: room)
        }
    }
}

/// The text view's requests.
extension ComposerController: ComposerTextViewActions {
    /// Whether the autocomplete popup shows.
    package var popupVisibility: PopupVisibility {
        autocomplete.visibility
    }

    /// Whether a reply, an edit or a thread started from the main timeline is active: anything but the composer's
    /// resting mode, which Escape returns to.
    package var replyState: ReplyState {
        model.mode == model.restingMode && pollDraft == nil ? .none : .replyingOrEditing
    }

    /// Sends, or hands Return to the owner of a composer that sends nothing itself.
    package func composerShouldSend(_ view: ComposerTextView) {
        if let sendsInstead {
            sendsInstead()
        } else {
            send()
        }
    }

    /// Up in an empty composer: the host edits its last own message in place; this composer stays as it is.
    package func composerShouldEditLastMessage(_ view: ComposerTextView) {
        guard case .message(let message) = host?.composerLastOwnMessage(self) ?? .none else {
            return
        }
        host?.composer(self, editInPlace: message)
    }

    /// Escape: cancels a reply or an edit; an edit's text leaves the composer with it, and its suggestions panel with
    /// the text.
    package func composerShouldCancelReplyOrEdit(_ view: ComposerTextView) {
        // The reply row goes before the poll editor (DESIGN 3.11.12's Escape order).
        if model.mode == model.restingMode, pollDraft != nil {
            cancelPoll()
            return
        }
        if case .edit = model.mode {
            autocomplete.dismiss()
            textView.clear()
        }
        model.cancelReplyOrEdit()
        stateChanged()
    }

    /// Escape with nothing to cancel.
    package func composerShouldReturnFocus(_ view: ComposerTextView) {
        host?.composerReturnFocus(self)
    }

    /// Tab outside a code block.
    package func composer(_ view: ComposerTextView, moveFocus direction: FocusDirection) {
        host?.composer(self, moveFocus: direction)
    }

    /// A key the popup owns.
    package func composer(_ view: ComposerTextView, popupCommand command: AutocompleteCommand) {
        autocomplete.handle(command, in: view)
    }

    /// A committed change: a waiting restore, the notice goes (the user edited the text it refers to, DESIGN.md 3.11.8),
    /// autocomplete, composing signals and the draft save.
    package func composerDidCommitChange(_ view: ComposerTextView) {
        pendingAnswer = nil
        if view.string.isEmpty && attachments.isEmpty && pollDraft == nil { changeDraftReview(to: false) }
        host?.composerDidEditText(self)
        changedByPerson = true
        applyPendingRestore()
        if notice != nil {
            notice = nil
        }
        autocomplete.textChanged(in: view)
        if view.string.isEmpty {
            deliver(signals.ended(at: time.continuousNow))
        } else {
            deliver(signals.keystroke(at: time.continuousNow))
            if let room = model.room {
                signalSink?.typed(in: room, by: self, stopsAt: signals.stopDeadline)
            }
        }
        scheduleDraftSave()
        stateChanged()
    }

    /// Removes every attachment chip and returns them, in the order they were pasted.
    func takeAttachments(forSend: Bool = false) -> [ComposerAttachment] {
        let taken = attachments
        guard !taken.isEmpty else {
            return []
        }
        // A file-only send never clears the text view. It still ends this
        // draft, including changes to a caption the writer decided to remove.
        if forSend { undo.removeAllActions() }
        else { undo.removeAllActions(withTarget: self) }
        attachments = []
        submittedFilesRevision = forSend ? attachmentsRevision : nil
        // Sent or taken: the same pasteboard content may be pasted again as a new chip.
        pastedChangeCounts.removeAll()
        host?.composerAttachmentsChanged(self)
        // A send publishes the new state once the queue or host holds its files.
        if !forSend { stateChanged() }
        return taken
    }

    /// Files or images pasted or dropped: each pasteboard content becomes chips once. An account that may not upload
    /// (a guest, ES 1.4.7) gets no chip; the host explains why instead.
    package func composer(_ view: ComposerTextView, didPasteAttachments pasted: [ComposerAttachment], changeCount: Int) {
        guard !isEditing, !pastedChangeCounts.contains(changeCount) else {
            return
        }
        attach(pasted)
        pastedChangeCounts.insert(changeCount)
    }

    /// Long text pasted: asks whether to send it as a file; an account that may not upload is told why instead, and the
    /// text is not pasted.
    package func composer(_ view: ComposerTextView, offersToSendAsFile text: String) {
        guard model.capabilities.offers(.sendAttachment) else {
            host?.composer(self, needsFullAccountFor: .sendAttachment)
            return
        }
        prompts?.composerAsksToSendAsFile(byteCount: text.utf8.count) { [weak self] answer in
            guard let self, case .confirmed = answer else {
                return
            }
            self.host?.composer(self, sendAsFile: text)
        }
    }

    /// HTML pasted: parsed off the main actor, then inserted at the selection.
    package func composer(_ view: ComposerTextView, needsParsing html: String, spacing: PastedLineSpacing) {
        tasks.spawn { [weak self] in
            let document = await RichContent.parseDocument(html: spacing == .composer ? html : EmojiTable.resolvingPictures(in: html))
            switch spacing {
            case .composer: self?.textView.insert(document)
            case .paragraphs(let plain):
                self?.textView.insert(MessageParagraphs.forEditing(document, body: plain.map { UserText($0) }, pasted: true))
            }
        }
    }

    /// A selection inside a single link edits the whole label. Leave the actual selection alone until Save.
    package func composer(_ view: ComposerTextView, requestsLinkFor selection: NSRange) {
        guard let prompts else { return }
        let existing = view.link(containing: selection)
        let range = existing?.range ?? selection
        let words = view.plainText(in: range)
        prompts.composerAsksForLink(text: words, existingAddress: existing?.url.rawValue) { [weak view] answer in
            guard answer != .cancelled, let view, view.isEditable, !view.hasMarkedText(),
                view.selectedRange() == selection, view.plainText(in: range) == words,
                view.link(containing: selection)?.url == existing?.url else { return }
            switch answer {
            case .link(let url, let text):
                guard existing?.url != url || text != words else { return }
                let showsAddress = text == words && words == existing?.url.rawValue
                view.insertLink(url, text: showsAddress ? url.rawValue : text, replacing: range)
            case .remove:
                if existing != nil { view.removeLink(in: range) }
            case .cancelled:
                break
            }
        }
    }
}

/// The account's typing ledger times the composer's pauses (ES 1.8.6 rule 11).
extension ComposerController: TypingComposer {
    /// This editor was only a preview. None of its keystrokes were announced,
    /// so the first keystroke after opening the room starts a new typing interval.
    package func endPreview() {
        signals = ComposingSignals()
    }

    /// The policy's idle decision at `now`; the ledger sends the stop it gives.
    package func typingIdle(at now: ContinuousClock.Instant) -> TypingDecision {
        signals.idle(at: now)
    }

    /// When the policy's idle stop falls due.
    package var typingStopDeadline: TypingStopDeadline {
        signals.stopDeadline
    }

    /// The ledger stopped the room's typing (another room typed in, the composer released): the policy records the stop,
    /// which the ledger already sent.
    package func typingReleased(at now: ContinuousClock.Instant) {
        _ = signals.ended(at: now)
    }
}

/// The text view's undo manager.
extension ComposerController: NSTextViewDelegate {
    /// A caret move without an edit leaves the old query. Its popup must no
    /// longer capture Return, Tab or the arrows in the rest of the draft.
    package func textViewDidChangeSelection(_ notification: Notification) {
        guard let query = autocomplete.query, !textView.isInsertingText else { return }
        if textView.selectedRange() != NSRange(location: NSMaxRange(query.range), length: 0) {
            autocomplete.dismiss()
        }
    }

    /// The composer's own undo stack, so undo in one room's composer never reaches another's.
    package func undoManager(for view: NSTextView) -> UndoManager? {
        undo
    }
}

/// What draws a composer and redraws when it changes.
@MainActor
package protocol ComposerStateObserving: AnyObject {
    /// The composer's text, mode, notice or chips changed.
    func composerStateChanged(_ composer: ComposerController)
    /// The composer's glass on screen, which the autocomplete panel sits above; `nil` while it is not in a window.
    func composerFrameOnScreen() -> NSRect?
    /// The top of the first text line on screen while the formatting bar shows, which the panel covers; `nil` otherwise.
    func composerTextTopOnScreen() -> CGFloat?
    /// Return or Send in the poll editor asked to start `poll`; the composer stays the editor until `pollStarted()`.
    func composer(_ composer: ComposerController, startsPoll poll: PollStartDraft)
}

extension ComposerStateObserving {
    /// An observer without a formatting bar keeps the panel on the composer's edge.
    package func composerTextTopOnScreen() -> CGFloat? {
        nil
    }

    /// An observer that starts no polls ends the attempt at once, leaving the editor as it is.
    package func composer(_ composer: ComposerController, startsPoll poll: PollStartDraft) {
        composer.pollNotStarted()
    }
}

/// A document waiting to be put back into the composer.
enum PendingRestore {
    /// Nothing waits.
    case none
    /// This document waits for the composition to end.
    case document(RichDocument, handles: Set<UserId> = [])
}
