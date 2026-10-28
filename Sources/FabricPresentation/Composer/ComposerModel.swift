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
/// or edit relation of its mode, `m.mentions`, the HTML only when it shows the same visible text, C98) and submits
/// the command; the echo renders from the in-memory submission at once (DC 12.8). The composer clears when `send`
/// starts and keeps the document in memory until the power-safe inbox commit returns: on `diskFull` or any other
/// failure the document comes back as `restored` for the view to put back with a banner (backbone 5.2,
/// `composerKeepsTextWhenInboxReportsDiskFull`).
///
/// ```swift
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
    /// What the account may do (ES 1.4.7): a guest's composer takes no attachment.
    package let capabilities: LiveCapabilities
    /// The room's power rules and encryption (DC 9.7), which keep a refused room command and a guest's send the server
    /// would not take in the field (ES 1.8.6 rule 10, ES 1.4.7).
    private let rules: ComposerRoomRules
    /// Where sends go.
    private let sender: any MessageSending
    /// Names pills show in the plain body.
    private let names: any MentionNameLookup
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The mode.
    private var storedMode: ComposerMode
    /// The submission state.
    private var storedPhase = ComposerPhase.editing

    /// A composer of `room` in `mode`, sending through `sender`, for an account of `capabilities` (a full account's
    /// unless said otherwise) in a room whose rules `rules` reads (none unless said otherwise).
    package init(
        room: RoomId, mode: ComposerMode = .new, sender: any MessageSending, names: any MentionNameLookup = NoMentionNames(),
        capabilities: LiveCapabilities = LiveCapabilities(.member), rules: ComposerRoomRules = .notRead
    ) {
        self.room = room
        self.capabilities = capabilities
        self.rules = rules
        self.sender = sender
        self.names = names
        storedMode = mode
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

    /// Switches to replying, editing or a thread.
    package func setMode(_ mode: ComposerMode) {
        registrar.withMutation(of: self, keyPath: \.mode) {
            storedMode = mode
        }
    }

    /// Escape: cancels a reply or an edit; a thread composer stays in its thread.
    package func cancelReplyOrEdit() {
        switch storedMode {
        case .reply(_, .thread(let root)): setMode(.thread(root: root))
        case .reply(_, .main), .edit: setMode(.new)
        case .new, .thread: break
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
    /// the room's encryption is unknown the send goes ahead and the server decides (DESIGN 3.8.5).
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
        let send: SendRoomEventCommand
        do throws(CommandSubmitFailure) {
            send = try ComposerContent.command(room: room, document: document, msgtype: msgtype, mode: mode, names: names)
        } catch {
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
        switch mode {
        case .reply(_, .main), .edit: setMode(.new)
        case .reply(_, .thread(let root)): setMode(.thread(root: root))
        case .new, .thread: break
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

/// Builds the event content of a composer send (ES 1.8.6, 1.7.6): FabricRichText's outgoing text, then the relation
/// of the composer's mode.
nonisolated package enum ComposerContent {
    /// The send command of `document` as `msgtype` in `mode`.
    package static func command(
        room: RoomId, document: RichDocument, msgtype: TextMsgtype, mode: ComposerMode, names: some MentionNameLookup
    ) throws(CommandSubmitFailure) -> SendRoomEventCommand {
        let text = OutgoingText(draft: document, names: names)
        let message = text.messageContent(msgtype).jsonValue()
        let transaction = TransactionId.generate()
        let eventType: EventType
        do throws(IdentifierError) {
            eventType = try EventType("m.room.message")
        } catch {
            throw .storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "m.room.message is not a valid event type")))
        }
        switch mode {
        case .new:
            return SendRoomEventCommand(room: room, transaction: transaction, eventType: eventType, content: object(message))
        case .reply(let target, let thread):
            var relation: [JSONObject.Member] = [JSONObject.Member(key: "m.in_reply_to", value: ["event_id": .string(target.rawValue)])]
            if case .thread(let root) = thread {
                relation += [
                    JSONObject.Member(key: "rel_type", value: "m.thread"), JSONObject.Member(key: "event_id", value: .string(root.rawValue)),
                    JSONObject.Member(key: "is_falling_back", value: false),
                ]
            }
            return SendRoomEventCommand(
                room: room, transaction: transaction, eventType: eventType,
                content: adding(relation: JSONObject(members: relation), to: message), target: .event(target), thread: sendThread(thread))
        case .thread(let root):
            let relation = JSONObject(members: [
                JSONObject.Member(key: "rel_type", value: "m.thread"), JSONObject.Member(key: "event_id", value: .string(root.rawValue)),
                JSONObject.Member(key: "is_falling_back", value: true),
                JSONObject.Member(key: "m.in_reply_to", value: ["event_id": .string(root.rawValue)]),
            ])
            return SendRoomEventCommand(
                room: room, transaction: transaction, eventType: eventType, content: adding(relation: relation, to: message),
                thread: .thread(root: root))
        case .edit(let target, let previous):
            let outer = revisionMentions(text.mentions, beyond: previous)
            return SendRoomEventCommand(
                room: room, transaction: transaction, eventType: eventType, content: edit(of: target, replacing: message, mentioning: outer),
                kind: .edit, target: .event(target))
        }
    }

    /// The members of a JSON object value (an empty object for any other value, which `jsonValue()` never returns).
    private static func object(_ value: JSONValue) -> JSONObject {
        if case .object(let object) = value { object } else { JSONObject(members: []) }
    }

    /// `message` with `m.relates_to` set to `relation`.
    private static func adding(relation: JSONObject, to message: JSONValue) -> JSONObject {
        JSONObject(members: object(message).members.filter { $0.key != "m.relates_to" } + [JSONObject.Member(key: "m.relates_to", value: .object(relation))])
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

    /// The send timeline of a thread selection.
    private static func sendThread(_ thread: ThreadSelection) -> SendThread {
        switch thread {
        case .main: .main
        case .thread(let root): .thread(root: root)
        }
    }
}
