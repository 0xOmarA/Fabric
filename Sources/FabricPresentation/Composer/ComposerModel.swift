package import FabricCore
package import FabricRichText
package import FabricSync
package import FabricWork
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import Observation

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
    /// The room.
    package let room: RoomId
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
    /// Names pills show in the plain body.
    private let names: any MentionNameLookup
    /// Reads the latest thread event a thread message falls back to.
    private let fallback: any ThreadFallbackReading
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The mode.
    private var storedMode: ComposerMode
    /// The submission state.
    private var storedPhase = ComposerPhase.editing

    /// A composer of `room` for the account of `own`, belonging to `timeline` and starting in its mode, sending through
    /// `sender` with thread fallbacks from `fallback`, for an account of `capabilities` (a full account's unless said
    /// otherwise) in a room whose rules `rules` reads (none unless said otherwise).
    package init(
        room: RoomId, own: UserId, timeline: ThreadSelection, sender: any MessageSending, fallback: any ThreadFallbackReading,
        names: any MentionNameLookup = NoMentionNames(), capabilities: LiveCapabilities = LiveCapabilities(.member),
        rules: ComposerRoomRules = .notRead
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

    /// Switches to replying, editing or a thread.
    package func setMode(_ mode: ComposerMode) {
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

    /// Sends `draft`, reading its slash command first: a room command the account's capabilities or the room's rules
    /// already refuse is kept (ES 1.8.6 rule 10), every other one goes to the window.
    package func send(_ draft: RichDocument) async -> ComposerOutcome {
        switch SlashCommandParser.intent(of: draft) {
        case .message(let msgtype, let document): await submit(document, as: msgtype, restoring: draft)
        case .action(let action): gated(action)
        case .unknownCommand(let name): .confirmSendAsText(name)
        }
    }

    /// Sends `draft` as text exactly as typed, the user having confirmed that an unknown command is text.
    package func sendAsText(_ draft: RichDocument) async -> ComposerOutcome {
        await submit(draft, as: .text, restoring: draft)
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
    /// fallback target is read while the phase is `preparing`, so a second Return in the meantime sends nothing.
    private func submit(_ document: RichDocument, as msgtype: TextMsgtype, restoring draft: RichDocument) async -> ComposerOutcome {
        guard case .editing = storedPhase else {
            return .busy
        }
        let action = Self.action(for: storedMode)
        let account = capabilities.current
        guard account.availability(of: action, in: rules.current.encryption) != .needsFullAccount else {
            return .needsFullAccount(account.refusedAction(for: action))
        }
        let mode = storedMode
        setPhase(.preparing)
        let target: ThreadFallbackTarget =
            switch mode.placement?.fallbackThread {
            case .some(let root): await fallback.target(inThreadOf: root, in: room)
            case .none: .root
            }
        let send: SendRoomEventCommand
        do throws(CommandSubmitFailure) {
            send = try ComposerContent.command(
                room: room, own: own, document: document, msgtype: msgtype, mode: mode, fallback: target, names: names)
        } catch {
            setPhase(.editing)
            return .restored(draft, error)
        }
        setPhase(.submitting(send.transaction))
        do throws(CommandSubmitFailure) {
            try await sender.submit(send)
        } catch {
            setPhase(.editing)
            return .restored(draft, error)
        }
        setPhase(.editing)
        if storedMode == mode {
            setMode(restingMode)
        }
        return .sent(send.transaction)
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

/// Where the composer's sends go: the account's `SendSubmitter`, which records the echo and durably records the
/// command (DC 12.8).
nonisolated package protocol MessageSending: Sendable {
    /// Records `send`'s echo and its command.
    func submit(_ send: SendRoomEventCommand) async throws(CommandSubmitFailure)
}

/// The account's send submitter serves composers, as commands of the interface.
extension SendSubmitter: MessageSending {
    /// Submits `send` with origin `.ui`.
    nonisolated package func submit(_ send: SendRoomEventCommand) async throws(CommandSubmitFailure) {
        _ = try await submit(send, origin: .ui)
    }
}

/// Builds the event content of a composer send (ES 1.8.6, 1.7.6): FabricRichText's outgoing text without the sender in
/// `m.mentions`, then the relation of the composer's mode from `MessageRelation`, the one builder text, media and
/// stickers share.
nonisolated package enum ComposerContent {
    /// The send command of `document` as `msgtype` in `mode`, sent by `own`: no `m.mentions.user_ids` (the message's,
    /// an edit's `m.new_content`'s or an edit's outer one) names `own`, since outgoing messages cannot self-notify
    /// (`mentions.md` 34 to 36). A thread message falls back to `fallback`, the latest event of its thread.
    package static func command(
        room: RoomId, own: UserId, document: RichDocument, msgtype: TextMsgtype, mode: ComposerMode, fallback: ThreadFallbackTarget,
        names: some MentionNameLookup
    ) throws(CommandSubmitFailure) -> SendRoomEventCommand {
        let text = OutgoingText(draft: document, names: names).sent(by: own)
        let message = text.messageContent(msgtype).jsonValue()
        let transaction = TransactionId.generate()
        let eventType: EventType
        do throws(IdentifierError) {
            eventType = try EventType("m.room.message")
        } catch {
            throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "m.room.message is not a valid event type")))
        }
        let placement: MessagePlacement
        switch mode {
        case .edit(let target, let previous):
            let outer = revisionMentions(text.mentions, beyond: previous)
            return SendRoomEventCommand(
                room: room, transaction: transaction, eventType: eventType, content: edit(of: target, replacing: message, mentioning: outer),
                kind: .edit, target: .event(target))
        case .new: placement = .main
        case .thread(let root): placement = .thread(root: root)
        case .reply(let target, let thread): placement = .reply(to: target, thread)
        }
        let relation = placement.relation(fallback: fallback)
        return SendRoomEventCommand(
            room: room, transaction: transaction, eventType: eventType, content: relation.applied(to: object(message)), target: relation.target,
            thread: relation.sendThread)
    }

    /// The members of a JSON object value (an empty object for any other value, which `jsonValue()` never returns).
    private static func object(_ value: JSONValue) -> JSONObject {
        if case .object(let object) = value { object } else { JSONObject(members: []) }
    }

    /// The edit content of `target`: the fallback body with `* `, `m.new_content` the new message with the full
    /// mentions of the new version, and the outer `m.mentions` set to `outer`, the mentions due to this revision
    /// (DC 12.7, spec "Event replacements", "Edits of events with mentions"). The outer object is always present, so
    /// receivers never fall back to matching the fallback body.
    private static func edit(of target: EventId, replacing message: JSONValue, mentioning outer: MentionsContent) -> JSONObject {
        let new = object(message)
        var fallback = JSONObject(
            members: new.members.map { member -> JSONObject.Member in
                switch (member.key, member.value) {
                case ("body", .string(let body)): JSONObject.Member(key: "body", value: .string("* " + body))
                case ("formatted_body", .string(let body)): JSONObject.Member(key: "formatted_body", value: .string("* " + body))
                default: member
                }
            })
        fallback["m.mentions"] = outer.jsonValue()
        fallback["m.new_content"] = .object(new)
        fallback["m.relates_to"] = ["rel_type": "m.replace", "event_id": .string(target.rawValue)]
        return fallback
    }

    /// The mentions due to an edit revision: the users `new` mentions that `previous` (the edited revision's
    /// mentions) does not, in `new`'s order, and `room: true` only when `@room` is newly added; an unchanged set gives
    /// an empty object, so the edit pings no one again.
    private static func revisionMentions(_ new: MentionsContent, beyond previous: DocumentMentions) -> MentionsContent {
        let added = (new.userIds ?? []).filter { !previous.users.contains($0) }
        let room: Bool? =
            switch (new.room, previous.room) {
            case (true?, .absent): true
            case (true?, .present), (false?, _), (nil, _): nil
            }
        return MentionsContent(userIds: added.isEmpty ? nil : added, room: room)
    }
}
