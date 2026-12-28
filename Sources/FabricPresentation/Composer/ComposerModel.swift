package import FabricCore
package import FabricRichText
package import FabricSync
package import FabricWork
internal import Observation
internal import FabricStore

/// The model behind one composer (main, thread or edit; ES 1.8.6): its mode, the in-memory submission of a send and
/// its restore on failure.
///
/// The view's text storage is the single source of truth while the user types; at Return the view serialises it into
/// a `RichDocument` and calls `send`. The model reads the slash command, builds the event content (the reply, thread
/// or edit relation of its mode, `m.mentions` without the account's own user, the HTML only when it shows the same
/// visible text, C98) and submits the command; the echo renders from the in-memory submission at once (DC 12.8). The
/// composer clears when `send` starts and keeps the document in memory until the power-safe inbox commit returns: on
/// `diskFull` or any other failure the document comes back as `restored` for the view to put back with a banner
/// (backbone 5.2, `composerKeepsTextWhenInboxReportsDiskFull`).
///
/// A composer belongs to one timeline (`timeline`): the main timeline's starts and rests in `.new`, a thread view's in
/// `.thread(root:)`, so whatever is typed in a thread view goes into the thread (R077). A reply, an edit or a thread
/// started from the main timeline (Reply in Thread, `beginThread(root:)`) is a mode for one send: the send, Escape and
/// an attachment-only send return to the timeline's own mode. A thread message's reply fallback names the latest event
/// of the thread, read when the message is sent (`ThreadFallbackReading`, R086).
///
/// ```swift
/// let composer = ComposerModel(room: room, own: me, timeline: .thread(root: root), sender: sends, fallback: fallback)
/// switch await composer.send(document) {
/// case .sent: break
/// case .restored(let document, let failure): textView.restore(document); banner.show(failure)
/// case .action(let action): menus.perform(action)
/// case .confirmSendAsText(let name): askToSendAsText(name)
/// }
/// ```
package final class ComposerModel: Observable {
    /// The room; none for New Message's composer before its conversation exists, whose first message goes to the
    /// window's starter instead (`firstMessage(of:)`).
    package let room: RoomId?
    /// The account's own user, whom outgoing `m.mentions` never name (`mentions.md` 34 to 36).
    package let own: UserId
    /// The timeline the composer belongs to: the main timeline, or the thread of a root.
    package let timeline: ThreadSelection
    /// What the account may do (ES 1.4.7): a guest's composer takes no attachment.
    package let capabilities: LiveCapabilities
    /// The room's power rules and encryption (DC 9.7), which keep a refused room command and a guest's send the server
    /// would not take in the field (ES 1.8.6 rule 10, ES 1.4.7).
    private let rules: ComposerRoomRules
    /// Where sends go.
    private let sender: any MessageSending
    /// Runs once a send's command is built and before it is submitted, with its transaction: the composer records then
    /// that its draft's text is being sent (ES 1.8.6 rule 8). Nothing by default.
    package var beforeSubmitting: @MainActor (TransactionId) async -> Void = { _ in }
    /// Names pills show in the plain body.
    private let names: any MentionNameLookup
    /// Reads the latest thread event a thread message falls back to.
    private let fallback: any ThreadFallbackReading
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    private var storedMode: ComposerMode
    /// Content of the shown revision that is independent of the editable text attributes.
    private var originalEdit: ComposerEditOriginal?
    /// The submission state.
    private var storedPhase = ComposerPhase.editing

    /// A composer of `room` for the account of `own`, belonging to `timeline` and starting in its mode, sending through
    /// `sender` with thread fallbacks from `fallback`, for an account of `capabilities` (a full account's unless said
    /// otherwise) in a room whose rules `rules` reads (none unless said otherwise).
    package convenience init(
        room: RoomId, own: UserId, timeline: ThreadSelection, sender: any MessageSending, fallback: any ThreadFallbackReading,
        names: any MentionNameLookup = NoMentionNames(), capabilities: LiveCapabilities = LiveCapabilities(.member),
        rules: ComposerRoomRules = .notRead
    ) {
        self.init(placed: room, own: own, timeline: timeline, sender: sender, fallback: fallback, names: names, capabilities: capabilities, rules: rules)
    }

    /// New Message's composer for the account of `own` (DESIGN.md 3.17.1): no room exists yet, so it sends nothing
    /// itself; its controller builds the first message (`firstMessage(of:)`) and the window starts the conversation with
    /// it.
    package convenience init(newConversationOf own: UserId, names: any MentionNameLookup = NoMentionNames(), capabilities: LiveCapabilities = LiveCapabilities(.member)) {
        self.init(placed: nil, own: own, timeline: .main, sender: NoRoomSends(), fallback: NoThreadFallback(), names: names, capabilities: capabilities, rules: .notRead)
    }

    private init(
        placed room: RoomId?, own: UserId, timeline: ThreadSelection, sender: any MessageSending, fallback: any ThreadFallbackReading,
        names: any MentionNameLookup, capabilities: LiveCapabilities, rules: ComposerRoomRules
    ) {
        self.room = room
        self.own = own
        self.timeline = timeline
        self.capabilities = capabilities
        self.rules = rules
        self.sender = sender
        self.fallback = fallback
        self.names = names
        storedMode = Self.restingMode(of: timeline)
    }

    /// What the composer will send.
    package var mode: ComposerMode {
        registrar.access(self, keyPath: \.mode)
        return storedMode
    }

    /// The submission state.
    package var phase: ComposerPhase {
        registrar.access(self, keyPath: \.phase)
        return storedPhase
    }

    /// The mode the composer rests in: its timeline's own.
    package var restingMode: ComposerMode {
        Self.restingMode(of: timeline)
    }

    /// Where a message sent now goes and what it answers: the mode's placement, or for an edit (which carries no file)
    /// the timeline's own. Attachments sent with the composer take it.
    package var placement: MessagePlacement {
        storedMode.placement ?? restingMode.placement ?? .main
    }

    /// The room's encryption as its rules read it; unknown while they are not read.
    package var roomEncryption: CapabilityEncryption {
        rules.current.encryption
    }

    /// Whether the room's rules refuse sending an event of `kind`, read for the type on the wire (`RoomCapabilities.send`):
    /// only a known denial refuses; rules not read yet, or an unknown answer, refuse nothing, and the server decides
    /// (DC 9.7).
    package func roomRefuses(_ kind: ComposedEventKind) -> Bool {
        guard case .read(let capabilities) = rules.current, let type = try? EventType(kind.plaintextType), case .denied = capabilities.send(type) else {
            return false
        }
        return true
    }

    /// Switches to replying, editing or a thread.
    package func setMode(_ mode: ComposerMode, original: ComposerEditOriginal? = nil) {
        originalEdit = original
        registrar.withMutation(of: self, keyPath: \.mode) {
            storedMode = mode
        }
    }

    /// Reply in Thread from the main timeline, and W14.6's thread overlay: the next message starts or continues the thread
    /// of `root`, as its plain thread form. A composer of another thread, and a root the thread rule rejects (`rooting`
    /// `.related`: the event relates to another, so a thread may not start from it), stay as they are; it returns whether
    /// the composer is now in the thread.
    @discardableResult
    package func beginThread(root: EventId, rooting: ThreadRooting) -> Bool {
        switch (timeline, rooting) {
        case (.thread(let own), _) where own == root:
            setMode(.thread(root: root))
            return true
        case (.thread, _), (.main, .related):
            return false
        case (.main, .mayRoot):
            setMode(.thread(root: root))
            return true
        }
    }

    /// A roomless model for a comment that rides along with something else, naming pills as this one does.
    package func comment() -> ComposerModel {
        ComposerModel(newConversationOf: own, names: names, capabilities: capabilities)
    }

    /// A composer of the same room, account, timeline, sender and rules that edits `event` in place (DESIGN.md C61): it
    /// starts in the edit mode with the `mentions` the shown revision makes, so its one send is the `m.replace` of the
    /// message, and this composer keeps its own mode and whatever it holds.
    package func editor(of event: EventId?, mentions: DocumentMentions) -> ComposerModel {
        let editor = ComposerModel(
            placed: room, own: own, timeline: timeline, sender: sender, fallback: fallback, names: names, capabilities: capabilities, rules: rules)
        editor.setMode(.edit(event, mentions: mentions))
        return editor
    }

    /// Escape: cancels a reply, an edit or a thread started from the main timeline, back to the timeline's own mode; a
    /// thread composer stays in its thread.
    package func cancelReplyOrEdit() {
        setMode(restingMode)
    }

    /// An attachment-only send went out in the current mode: a reply or a thread started for one send is over.
    package func finishAttachmentSend() {
        switch storedMode {
        case .reply, .thread: setMode(restingMode)
        case .new, .edit: break
        }
    }

    /// Told of each message this box submits, just before it is recorded: its window notes the send as its own
    /// (`TimelineModel.noteBoxSends`), so the send's echo, found by the window's next read, takes the window to its
    /// newest rows; a message sent into the room from anywhere else (a notification's reply, a connected program) does not.
    package var onSubmitting: (TransactionId) -> Void = { _ in }

    /// Asks this box's timeline to run the action once the echo of a send is drawn; false when it draws none, and the
    /// box then clears at once.
    package var whenEchoDrawn: @MainActor (SendRoomEventCommand, @escaping @MainActor () -> Void) -> Bool = { _, _ in false }

    /// Told of a submitted send whose inbox write failed, so its timeline drops the echo drawn from memory.
    package var onNotRecorded: (TransactionId) -> Void = { _ in }

    /// Sends `draft`, reading its slash command first: a room command the account's capabilities or the room's rules
    /// already refuse is kept (ES 1.8.6 rule 10), every other one goes to the window. An edit carries out no room command:
    /// a command that shapes the message (`/spoiler`, `/me`, `/shrug`, `/plain`) shapes the replacement, and a room
    /// command's text replaces the message's exactly as typed, so editing a message into "/leave" says "/leave" and
    /// leaves nothing.
    ///
    /// `mode` is the mode the draft was written in, when it differs from the composer's now: a send the person pressed
    /// while an earlier one was still being recorded waited behind it, and goes in the mode it was pressed in.
    ///
    /// `shown` runs once the send's echo is drawn, or at once when this box's timeline draws none, so the box clears in
    /// the frame its message appears.
    package func send(
        _ draft: RichDocument, in mode: ComposerMode? = nil, activityOccurrences: Set<String> = [], shown: (@MainActor () -> Void)? = nil
    ) async -> ComposerOutcome {
        let sending = mode ?? storedMode
        let editing: Bool
        if case .edit = sending { editing = true } else { editing = false }
        if editing, let originalEdit, originalEdit.keepsMessageKind(for: draft) {
            return await submit(draft, as: originalEdit.kind, restoring: draft, in: sending, activityOccurrences: activityOccurrences, shown: shown)
        }
        return switch SlashCommandParser.intent(of: draft) {
        case .message(let msgtype, let document):
            await submit(document, as: msgtype, restoring: draft, in: sending, activityOccurrences: activityOccurrences, shown: shown)
        case .action where editing: await submit(draft, as: .text, restoring: draft, in: sending, shown: shown)
        case .action(let action): gated(action)
        case .unknownCommand(let name): .confirmSendAsText(name)
        }
    }

    /// Sends `draft` as text exactly as typed, the user having confirmed that an unknown command is text.
    package func sendAsText(
        _ draft: RichDocument, in mode: ComposerMode? = nil, activityOccurrences: Set<String> = [], shown: (@MainActor () -> Void)? = nil
    ) async -> ComposerOutcome {
        await submit(draft, as: .text, restoring: draft, in: mode, activityOccurrences: activityOccurrences, shown: shown)
    }

    /// The mode a composer of `timeline` rests in.
    private static func restingMode(of timeline: ThreadSelection) -> ComposerMode {
        switch timeline {
        case .main: .new
        case .thread(let root): .thread(root: root)
        }
    }

    /// The outcome of the room command `action`: kept with its refusal, or handed to the window.
    private func gated(_ action: SlashAction) -> ComposerOutcome {
        switch SlashCommandGate.verdict(for: action, account: capabilities.current, room: rules.current, names: names) {
        case .carryOut: .action(action)
        case .refused(let refusal): .refused(refusal)
        case .needsFullAccount(let taken): .needsFullAccount(taken)
        }
    }

    /// The account action a send in `mode` takes (ES 1.4.7).
    private static func action(for mode: ComposerMode) -> AccountAction {
        switch mode {
        case .new: .sendText
        case .reply(_, .main): .reply
        case .reply(_, .thread), .thread: .replyInThread
        case .edit: .edit
        }
    }

    /// The command of `document` in the current mode, submitted; the composer restores `draft` on failure. A send the
    /// account is not offered in this room (a guest's on a server before v1.2 in an encrypted room, N03) is kept; while
    /// the room's encryption is unknown the send goes ahead and the server decides (DESIGN 3.8.5). A thread message's
    /// fallback target is read while the phase is `preparing`; a press made meanwhile is held by the composer's view and
    /// sent once this one is recorded (`ComposerController.send()`). `sending` is the mode the draft was written in.
    private func submit(
        _ document: RichDocument, as msgtype: TextMsgtype, restoring draft: RichDocument, in sending: ComposerMode? = nil,
        activityOccurrences: Set<String> = [], shown: (@MainActor () -> Void)? = nil
    ) async -> ComposerOutcome {
        guard case .editing = storedPhase, let room else {
            return .busy
        }
        guard !(sending ?? storedMode).awaitsRecording else { return .busy }
        let action = Self.action(for: sending ?? storedMode)
        let account = capabilities.current
        guard account.availability(of: action, in: rules.current.encryption) != .needsFullAccount else {
            return .needsFullAccount(account.refusedAction(for: action))
        }
        let mode = sending ?? storedMode
        setPhase(.preparing)
        let target: ThreadFallbackTarget =
            switch mode.placement?.fallbackThread {
            case .some(let root): await fallback.target(inThreadOf: root, in: room)
            case .none: .root
            }
        let send: SendRoomEventCommand
        do throws(CommandSubmitFailure) {
            guard let prepared = try await ComposerContent.prepare(
                room: room, own: own, document: document, msgtype: msgtype, mode: mode, fallback: target, names: names, editingBody: originalEdit?.body)
            else {
                setPhase(.editing)
                return .editTooLarge
            }
            send = prepared
        } catch {
            setPhase(.editing)
            return .restored(draft, error)
        }
        setPhase(.submitting(send.transaction))
        // The echo is drawn from memory while the draft's mark and the inbox write run (DC 12.8).
        sender.announce(send)
        onSubmitting(send.transaction)
        if let shown, !whenEchoDrawn(send, shown) {
            shown()
        }
        await beforeSubmitting(send.transaction)
        do throws(CommandSubmitFailure) {
            try await sender.submit(send, activityOccurrences: mode.placement == nil ? [] : activityOccurrences)
        } catch {
            onNotRecorded(send.transaction)
            setPhase(.editing)
            return .restored(draft, error)
        }
        setPhase(.editing)
        if storedMode == mode {
            setMode(restingMode)
        }
        return .sent(send.transaction)
    }

    /// The first message of a conversation that does not exist yet (New Message, DESIGN.md 3.17.1): `draft` as the
    /// `m.room.message` content the main timeline would send, `/me`, `/shrug` and the other commands that shape a message
    /// applied, any other slash text sent as typed; nil for an empty draft.
    package func firstMessage(of draft: RichDocument) -> FirstMessage? {
        guard !draft.blocks.isEmpty else {
            return nil
        }
        let (msgtype, document): (TextMsgtype, RichDocument) =
            switch SlashCommandParser.intent(of: draft) {
            case .message(let msgtype, let document): (msgtype, document)
            case .action, .unknownCommand: (.text, draft)
            }
        return FirstMessage(content: FabricSync.ComposerContent.messageContent(of: document, msgtype: msgtype, own: own, names: names))
    }

    /// Replaces the phase.
    private func setPhase(_ phase: ComposerPhase) {
        registrar.withMutation(of: self, keyPath: \.phase) {
            storedPhase = phase
        }
    }
}

/// What a send ended with.
package enum ComposerOutcome: Equatable {
    /// The inbox recorded the send; its echo carries this transaction.
    case sent(TransactionId)
    /// The inbox could not record it; the view puts this document back and shows the failure.
    case restored(RichDocument, CommandSubmitFailure)
    /// An edit too large to send. Keep the selection and let the writer shorten it.
    case editTooLarge
    /// A slash command for the menus.
    case action(SlashAction)
    /// A room command the room's rules refuse: the view keeps the text and shows the refusal (ES 1.8.6 rule 10).
    case refused(SlashRefusal)
    /// A send or room command the account is not offered (ES 1.4.7): the view keeps the text and the host explains it.
    case needsFullAccount(AccountAction)
    /// An unknown slash command: ask before sending it as text.
    case confirmSendAsText(String)
    /// A send is still being recorded; the view keeps the text.
    case busy
}

/// The kinds of event a composer's surfaces send, by the plaintext type the room's rules are asked about.
nonisolated package enum ComposedEventKind: Sendable, Equatable {
    /// `m.room.message`: text, files, photos and locations.
    case message
    /// `m.sticker`.
    case sticker
    /// A poll's start, in the spelling Fabric sends (`SendRoomEventCommand.pollStartType`).
    case pollStart

    var plaintextType: String {
        switch self {
        case .message: "m.room.message"
        case .sticker: "m.sticker"
        case .pollStart: SendRoomEventCommand.pollStartType
        }
    }
}

/// Where a composer reads its room's rules (DC 9.7).
package enum ComposerRoomRules {
    /// Nowhere: no command is refused for the room's rules, and the room's encryption is unknown.
    case notRead
    /// The room's live capabilities, which the timeline shows the same room with.
    case live(RoomCapabilitiesModel)

    /// The rules now.
    var current: RoomRules {
        switch self {
        case .notRead: .notRead
        case .live(let model): .read(model.current)
        }
    }
}

/// The room's encryption as a guest's sends read it (ES 1.4.7).
extension RoomRules {
    /// The room's encryption; unknown while the rules are not read.
    var encryption: CapabilityEncryption {
        switch self {
        case .notRead: .unknown
        case .read(let capabilities): capabilities.encryption
        }
    }
}

/// The composer's submission state.
package enum ComposerPhase: Equatable {
    /// The user is typing.
    case editing
    /// A send is being built: a thread message's fallback target is being read.
    case preparing
    /// A send is being recorded in the inbox.
    case submitting(TransactionId)
}

/// The composer's entry point to the send builder (ES 1.8.6, 1.7.6), which lives in FabricSync's `ComposerContent` so
/// agent access builds its sends with the same code (agent access 6.5); this forwarder only maps the composer's mode.
nonisolated package enum ComposerContent {
    /// Building HTML and validating imported Markdown can require parsing the entire message. Keep
    /// that work off the UI executor after Return has handed off the draft. Nil for an oversized edit.
    @concurrent static func prepare(
        room: RoomId, own: UserId, document: RichDocument, msgtype: TextMsgtype, mode: ComposerMode,
        fallback: ThreadFallbackTarget, names: some MentionNameLookup, editingBody: UserText?
    ) async throws(CommandSubmitFailure) -> SendRoomEventCommand? {
        let send = try command(room: room, own: own, document: document, msgtype: msgtype, mode: mode, fallback: fallback, names: names, editingBody: editingBody)
        return send.exceedsEditLimit(sender: own) ? nil : send
    }

    /// The send command of `document` as `msgtype` in `mode`, sent by `own`, as FabricSync's `ComposerContent` builds it.
    package static func command(
        room: RoomId, own: UserId, document: RichDocument, msgtype: TextMsgtype, mode: ComposerMode, fallback: ThreadFallbackTarget,
        names: some MentionNameLookup, editingBody: UserText? = nil
    ) throws(CommandSubmitFailure) -> SendRoomEventCommand {
        let moved: FabricSync.ComposerContent.Mode =
            switch mode {
            case .new: .placed(.main)
            case .thread(let root): .placed(.thread(root: root))
            case .reply(let target, let thread): .placed(.reply(to: target, thread))
            case .edit(let target, let mentions): .edit(target, mentions: mentions)
            }
        return try FabricSync.ComposerContent.command(
            room: room, own: own, document: document, msgtype: msgtype, mode: moved, fallback: fallback, names: names, editingBody: editingBody)
    }
}

/// The sends of a composer with no room (New Message before its conversation exists): it never submits one.
nonisolated private struct NoRoomSends: MessageSending {
    /// Nothing to send into.
    func submit(_ send: SendRoomEventCommand) async throws(CommandSubmitFailure) {}
}

/// The thread fallback of a composer with no room: it has no thread.
nonisolated private struct NoThreadFallback: ThreadFallbackReading {
    /// The root, as a message outside a thread has.
    func target(inThreadOf root: EventId, in room: RoomId) async -> ThreadFallbackTarget {
        .root
    }
}
