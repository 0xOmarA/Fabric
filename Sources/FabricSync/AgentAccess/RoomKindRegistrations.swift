package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork

/// The agent-access registrations of DC's room command kinds that the initial tools and fixtures use (agent access 4.2,
/// 6.3, CR-W12-50, CR-W12-53 (10)): every value's class, preview, waits, failure reasons, cancel rule and status
/// reading, declared beside the kinds so `drafts.prepare` accepts them.
///
/// | Kind | Classes | Succeeds when |
/// |------|---------|---------------|
/// | `sync.sendRoomEvent` | `converse` | the outgoing row reaches `sent(event)`, or `event_txn` names the placed event; cancelled with `sync.cancelOutgoing` |
/// | `sync.membership` | own values `membership`; values that target another person `moderation` | the store shows the target's (or the user's own) membership the change leads to; the intent succeeds only once it does |
/// | `sync.setState` | `m.room.name`, `m.room.topic`, `m.room.avatar` `roomSettings`; every other type `moderation` | the intent succeeds |
/// | `sync.markRead` | `converse` | it is imported: the import stores the marker |
/// | `sync.openDM` | `converse` | its kept intent names the created room (`RoomCreations`) |
/// | `sync.cancelOutgoing` | `.cancellation` | it is imported: the import cancels the item |
///
/// Once a command's intent row is gone (the engine deletes most at success, backbone 4.2) or when its kind creates none of
/// the command's ID, the status is read from the payload `AgentCommands` kept at import: an imported agent-access
/// command with no intent row succeeded, since failed and cancelled rows are kept.
package enum RoomKindRegistrations {
    /// The registrations of DC's room kinds, for a composition's `RegisteredKinds`.
    package static let all: [KindRegistration] = [
        KindRegistration(SendRoomEventCommand.self, intentKinds: [SendRoomEventKind.id]),
        KindRegistration(MembershipCommand.self, intentKinds: [MembershipKind.id]),
        KindRegistration(SetStateCommand.self, intentKinds: [SetStateKind.id]),
        KindRegistration(MarkReadCommand.self, intentKinds: []),
        KindRegistration(OpenDMCommand.self, intentKinds: [OpenDMKind.id]),
        KindRegistration(CancelOutgoingCommand.self, intentKinds: []),
    ]
}

/// A room and an event: the success of a send or a read marker.
package struct RoomEventSuccess: KindSuccess {
    /// The room.
    package let room: RoomId
    /// The event.
    package let event: EventId

    /// A success from its parts.
    package init(room: RoomId, event: EventId) {
        self.room = room
        self.event = event
    }

    /// Decodes `{"room", "event"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        event = try json.decode(EventId.self, at: "event")
    }

    /// Encodes `{"room", "event"}`.
    package func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "event": event.jsonValue()]
    }
}

/// A room: the success of a command whose effect is the room itself.
package struct RoomSuccess: KindSuccess {
    /// The room.
    package let room: RoomId

    /// A success in `room`.
    package init(room: RoomId) {
        self.room = room
    }

    /// Decodes `{"room"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
    }

    /// Encodes `{"room"}`.
    package func jsonValue() -> JSONValue {
        ["room": room.jsonValue()]
    }
}

/// A membership change that holds: the room, whose membership changed, and to what.
package struct MembershipSuccess: KindSuccess {
    /// The room.
    package let room: RoomId
    /// The change that holds, naming the person for a targeted value.
    package let change: MembershipAction

    /// A success from its parts.
    package init(room: RoomId, change: MembershipAction) {
        self.room = room
        self.change = change
    }

    /// Decodes `{"room", "change"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        change = try json.decode(MembershipAction.self, at: "change")
    }

    /// Encodes `{"room", "change"}`.
    package func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "change": change.jsonValue()]
    }
}

/// A state event in place: its room, type and key.
package struct StateSuccess: KindSuccess {
    /// The room.
    package let room: RoomId
    /// The state event type.
    package let eventType: EventType
    /// The state key.
    package let stateKey: StateKey

    /// A success from its parts.
    package init(room: RoomId, eventType: EventType, stateKey: StateKey) {
        self.room = room
        self.eventType = eventType
        self.stateKey = stateKey
    }

    /// Decodes `{"room", "type", "key"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        eventType = try json.decode(EventType.self, at: "type")
        stateKey = StateKey(try json.decode(String.self, at: "key"))
    }

    /// Encodes `{"room", "type", "key"}`.
    package func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "type": eventType.jsonValue(), "key": .string(stateKey.rawValue)]
    }
}

/// The shared parts of the room kinds' registrations.
enum RoomKindDefaults {
    /// The waits every room command can meet, each ending by itself.
    static let waits = [
        RegisteredWait(reason: .forNetwork, bound: "DC's retry policy gives up"),
        RegisteredWait(reason: .forOwner, bound: "the next owner imports it"),
        RegisteredWait(reason: .rateLimitedByServer, bound: "the server's retry_after_ms"),
    ]
}

extension SendRoomEventCommand: RegisteredCommandPayload {
    /// The room and the sent event.
    package typealias Success = RoomEventSuccess

    /// Every message and attachment send is `converse`.
    package var actionClass: PayloadActionClass {
        .is(.converse)
    }

    /// The conversation and the message as composed.
    package var preview: CommandPreview {
        CommandPreview(rows: [PreviewRow(label: "Conversation", value: .conversation(room)), PreviewRow(label: "Message", value: .messageContent)], stepLine: .none)
    }

    /// Any context.
    package static let submission = SubmissionRule.anyContext
    /// The agent submits it.
    package static let consent = ConsentRule.agentSubmits
    /// The server's refusal.
    package static let failureReasons = [
        KindFailureReason(code: "not_permitted", retry: .final, sentence: "The server did not let you send this message.")
    ]
    /// The room's waits.
    package static let waits = RoomKindDefaults.waits
    /// A queued send is cancelled with `sync.cancelOutgoing`.
    package static let cancelRule = CancelRule.command(CancelOutgoingCommand.kind)

    /// The outgoing row's phase: uploading with its progress, sent with its event, waiting while queued.
    package static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<RoomEventSuccess> {
        guard case .found(let payload) = try IntentRecords.payload(of: intent.id, as: SendRoomEventKind.self, in: snapshot),
            case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: snapshot)
        else {
            return .followIntent
        }
        switch record.phase {
        case .uploading(let done, let total): return .running(.measured(done: done, total: total))
        case .sent(let event): return .succeeded(RoomEventSuccess(room: payload.room, event: event))
        case .queued, .waiting: return .waiting(.forOwner)
        case .sending, .blocked, .failed: return .followIntent
        }
    }

    /// The sent event: the outgoing row's while it is kept, `event_txn`'s once the event is placed and the row gone.
    package static func reading(afterIntentOf command: CommandID, payload: SendRoomEventCommand, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<RoomEventSuccess>
    {
        if case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: snapshot) {
            guard case .sent(let event) = record.phase else {
                return .notYetVisible
            }
            return .succeeded(RoomEventSuccess(room: payload.room, event: event))
        }
        guard let nid = try snapshot.query(EventTransactionQuery.byTransaction, payload.transaction.rawValue).first,
            case .interned(let event) = try snapshot.identifier(of: nid)
        else {
            return .unknown
        }
        return .succeeded(RoomEventSuccess(room: payload.room, event: event))
    }

    /// The conversation and the message, from the intent.
    package static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        guard case .found(let payload) = try IntentRecords.payload(of: intent.id, as: SendRoomEventKind.self, in: snapshot) else {
            return .unavailable
        }
        return .preview(
            CommandPreview(rows: [PreviewRow(label: "Conversation", value: .conversation(payload.room)), PreviewRow(label: "Message", value: .messageContent)], stepLine: .none))
    }
}

extension MembershipCommand: RegisteredCommandPayload {
    /// The room and the change that holds.
    package typealias Success = MembershipSuccess

    /// Own values are `membership`; every value that targets another person is `moderation` (agent access 4.2).
    package var actionClass: PayloadActionClass {
        switch action {
        case .join, .leave, .knock, .forget: .is(.membership)
        case .invite, .kick, .ban, .unban: .is(.moderation)
        }
    }

    /// The conversation, the person for a targeted value, the change, and Fabric's line for each step-class value.
    package var preview: CommandPreview {
        let conversation = PreviewRow(label: "Conversation", value: .conversation(room))
        switch action {
        case .join: return CommandPreview(rows: [conversation, PreviewRow(label: "Change", value: .fabric("Join"))], stepLine: .none)
        case .leave: return CommandPreview(rows: [conversation, PreviewRow(label: "Change", value: .fabric("Leave"))], stepLine: .none)
        case .knock: return CommandPreview(rows: [conversation, PreviewRow(label: "Change", value: .fabric("Ask to join"))], stepLine: .none)
        case .forget: return CommandPreview(rows: [conversation, PreviewRow(label: "Change", value: .fabric("Forget"))], stepLine: .none)
        case .invite(let person):
            return CommandPreview(
                rows: [conversation, PreviewRow(label: "Person", value: .person(person)), PreviewRow(label: "Change", value: .fabric("Invite"))],
                stepLine: .line("This invites someone to a conversation."))
        case .kick(let person):
            return CommandPreview(
                rows: [conversation, PreviewRow(label: "Person", value: .person(person)), PreviewRow(label: "Change", value: .fabric("Remove"))],
                stepLine: .line("This removes someone from a conversation."))
        case .ban(let person):
            return CommandPreview(
                rows: [conversation, PreviewRow(label: "Person", value: .person(person)), PreviewRow(label: "Change", value: .fabric("Ban"))],
                stepLine: .line("This bans someone from a conversation."))
        case .unban(let person):
            return CommandPreview(
                rows: [conversation, PreviewRow(label: "Person", value: .person(person)), PreviewRow(label: "Change", value: .fabric("Lift the ban"))],
                stepLine: .line("This lets a banned person join a conversation again."))
        }
    }

    /// Any context, by the value's class.
    package static let submission = SubmissionRule.anyContext
    /// The agent submits it (after the user's step for a moderation value).
    package static let consent = ConsentRule.agentSubmits
    /// The server's 403, and a targeted person who is not in the conversation.
    package static let failureReasons = [
        KindFailureReason(code: "not_permitted", retry: .final, sentence: "The server did not allow this change."),
        KindFailureReason(code: "person_not_in_conversation", retry: .final, sentence: "That person is not in the conversation."),
    ]
    /// The room's waits.
    package static let waits = RoomKindDefaults.waits
    /// Cancelled only while queued.
    package static let cancelRule = CancelRule.beforeImportOnly

    /// Succeeded once the store shows the membership the change leads to (the target's member event, or the user's own
    /// room row for an own value), whatever the intent's state; otherwise the intent's state decides.
    package static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<MembershipSuccess> {
        guard case .found(let payload) = try IntentRecords.payload(of: intent.id, as: MembershipKind.self, in: snapshot),
            try payload.holds(in: snapshot)
        else {
            return .followIntent
        }
        return .succeeded(MembershipSuccess(room: payload.room, change: payload.action))
    }

    /// Its intent is deleted only once the store showed the change (the kind's observation), so a command with no intent
    /// row succeeded; the store still showing the membership is not required, since the target may have moved on since.
    package static func reading(afterIntentOf command: CommandID, payload: MembershipCommand, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<MembershipSuccess>
    {
        .succeeded(MembershipSuccess(room: payload.room, change: payload.action))
    }

    /// The command's own preview: the intent keeps the command.
    package static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        guard case .found(let payload) = try IntentRecords.payload(of: intent.id, as: MembershipKind.self, in: snapshot) else {
            return .unavailable
        }
        return .preview(payload.preview)
    }
}

extension MembershipCommand {
    /// Whether the store shows the membership this change leads to: the user's own room row for `join`, `leave` and
    /// `knock`, the target's member event for a targeted value; `forget` has no membership to show.
    func holds(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return false
        }
        let target: UserId
        let expected: ExpectedMembership
        switch action {
        case .join, .leave, .knock:
            guard case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot) else {
                return false
            }
            let own: ExpectedMembership =
                switch action {
                case .join: .join
                case .knock: .knock
                case .leave, .forget, .invite, .kick, .ban, .unban: .leave
                }
            return ExpectedMembership(own: meta.ownMembership) == own
        case .forget:
            return false
        case .invite(let person): (target, expected) = (person, .invite)
        case .kick(let person): (target, expected) = (person, .leave)
        case .unban(let person): (target, expected) = (person, .leave)
        case .ban(let person): (target, expected) = (person, .ban)
        }
        guard case .interned(let user) = try snapshot.lookup(target),
            let stored = try snapshot.query(MemberMembershipQuery.ofMember, Parameters(nid, user)).first?.membership
        else {
            return false
        }
        return ExpectedMembership(stored: stored) == expected
    }
}

extension SetStateCommand: RegisteredCommandPayload {
    /// The room, type and key.
    package typealias Success = StateSuccess

    /// A conversation's name, topic and picture are `roomSettings`; every other state type is `moderation`.
    package var actionClass: PayloadActionClass {
        switch eventType.rawValue {
        case "m.room.name", "m.room.topic", "m.room.avatar": .is(.roomSettings)
        default: .is(.moderation)
        }
    }

    /// The conversation and the setting, with Fabric's line for a moderation value.
    package var preview: CommandPreview {
        let rows = [PreviewRow(label: "Conversation", value: .conversation(room)), PreviewRow(label: "Setting", value: .fabric(eventType.rawValue))]
        switch actionClass {
        case .is(.roomSettings): return CommandPreview(rows: rows, stepLine: .none)
        case .is, .bySender, .cancellation: return CommandPreview(rows: rows, stepLine: .line("This changes who can do what in a conversation."))
        }
    }

    /// Any context, by the value's class.
    package static let submission = SubmissionRule.anyContext
    /// The agent submits it.
    package static let consent = ConsentRule.agentSubmits
    /// The server's 403.
    package static let failureReasons = [KindFailureReason(code: "not_permitted", retry: .final, sentence: "The server did not allow this change.")]
    /// The room's waits.
    package static let waits = RoomKindDefaults.waits
    /// Cancelled only while queued.
    package static let cancelRule = CancelRule.beforeImportOnly

    /// A succeeded intent's state is in place.
    package static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<StateSuccess> {
        guard intent.state == .succeeded, case .found(let payload) = try IntentRecords.payload(of: intent.id, as: SetStateKind.self, in: snapshot) else {
            return .followIntent
        }
        return .succeeded(StateSuccess(room: payload.command.room, eventType: payload.command.eventType, stateKey: payload.command.stateKey))
    }

    /// Its intent is deleted only when it succeeded, so a command with no intent row put its event in place.
    package static func reading(afterIntentOf command: CommandID, payload: SetStateCommand, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<StateSuccess>
    {
        .succeeded(StateSuccess(room: payload.room, eventType: payload.eventType, stateKey: payload.stateKey))
    }

    /// The command's own preview: the intent keeps the command.
    package static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        guard case .found(let payload) = try IntentRecords.payload(of: intent.id, as: SetStateKind.self, in: snapshot) else {
            return .unavailable
        }
        return .preview(payload.command.preview)
    }
}

extension MarkReadCommand: RegisteredCommandPayload {
    /// The room and the event read up to.
    package typealias Success = RoomEventSuccess

    /// A read receipt others see: `converse`.
    package var actionClass: PayloadActionClass {
        .is(.converse)
    }

    /// The conversation marked read.
    package var preview: CommandPreview {
        CommandPreview(rows: [PreviewRow(label: "Conversation", value: .conversation(room)), PreviewRow(label: "Change", value: .fabric("Mark as read"))], stepLine: .none)
    }

    /// Any context.
    package static let submission = SubmissionRule.anyContext
    /// The agent submits it.
    package static let consent = ConsentRule.agentSubmits
    /// None of its own.
    package static let failureReasons: [KindFailureReason] = []
    /// The room's waits.
    package static let waits = RoomKindDefaults.waits
    /// Cancelled only while queued.
    package static let cancelRule = CancelRule.beforeImportOnly

    /// Its marker intents follow their own state.
    package static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<RoomEventSuccess> {
        .followIntent
    }

    /// The import stored the marker (and queued its sends as intents of their own): imported is succeeded.
    package static func reading(afterIntentOf command: CommandID, payload: MarkReadCommand, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<RoomEventSuccess>
    {
        .succeeded(RoomEventSuccess(room: payload.room, event: payload.event))
    }

    /// Its marker intents do not keep the command.
    package static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        .unavailable
    }
}

extension OpenDMCommand: RegisteredCommandPayload {
    /// The new room.
    package typealias Success = RoomSuccess

    /// Starting a chat with one person is `converse` (agent access 4.2).
    package var actionClass: PayloadActionClass {
        .is(.converse)
    }

    /// The person.
    package var preview: CommandPreview {
        CommandPreview(rows: [PreviewRow(label: "Person", value: .person(user)), PreviewRow(label: "Change", value: .fabric("Start a direct chat"))], stepLine: .none)
    }

    /// Any context.
    package static let submission = SubmissionRule.anyContext
    /// The agent submits it.
    package static let consent = ConsentRule.agentSubmits
    /// The server's refusal.
    package static let failureReasons = [KindFailureReason(code: "not_permitted", retry: .final, sentence: "The server did not let you start this chat.")]
    /// The room's waits.
    package static let waits = RoomKindDefaults.waits
    /// Cancelled only while queued.
    package static let cancelRule = CancelRule.beforeImportOnly

    /// Succeeded once the kept intent names the created room (`RoomCreations`); otherwise the intent's state decides.
    package static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<RoomSuccess> {
        guard intent.state == .succeeded, case .known(let room) = try RoomCreations.room(of: intent.id, in: snapshot) else {
            return .followIntent
        }
        return .succeeded(RoomSuccess(room: room))
    }

    /// The kind keeps its succeeded rows, so a command with no intent row names nothing.
    package static func reading(afterIntentOf command: CommandID, payload: OpenDMCommand, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<RoomSuccess>
    {
        .unknown
    }

    /// The room creation's intent does not keep the command's shape.
    package static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        .unavailable
    }
}

extension CancelOutgoingCommand: RegisteredCommandPayload {
    /// The room of the cancelled item.
    package typealias Success = RoomSuccess

    /// Only stops one of the client's own sends.
    package var actionClass: PayloadActionClass {
        .cancellation
    }

    /// The conversation whose queued message is cancelled.
    package var preview: CommandPreview {
        CommandPreview(rows: [PreviewRow(label: "Conversation", value: .conversation(room)), PreviewRow(label: "Change", value: .fabric("Cancel a message not sent yet"))], stepLine: .none)
    }

    /// Any context (the gateway's cancel route).
    package static let submission = SubmissionRule.anyContext
    /// The agent submits it.
    package static let consent = ConsentRule.agentSubmits
    /// None of its own.
    package static let failureReasons: [KindFailureReason] = []
    /// It never waits.
    package static let waits: [RegisteredWait] = []
    /// It is never cancelled.
    package static let cancelRule = CancelRule.beforeImportOnly

    /// It creates no intent.
    package static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<RoomSuccess> {
        .followIntent
    }

    /// The import cancelled the item (the send's own status shows it cancelled): imported is succeeded.
    package static func reading(afterIntentOf command: CommandID, payload: CancelOutgoingCommand, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<RoomSuccess>
    {
        .succeeded(RoomSuccess(room: payload.room))
    }

    /// It creates no intent.
    package static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        .unavailable
    }
}
