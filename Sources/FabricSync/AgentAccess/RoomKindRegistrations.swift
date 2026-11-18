package import FabricCore
internal import FabricE2EE
package import FabricJSON
package import FabricStore
package import FabricWork

/// The agent-access registrations of DC's room command kinds that the initial tools and fixtures use (agent access 4.2,
/// 6.3, CR-W12-50, CR-W12-53 (10)): every value's class, preview, waits, failure reasons, cancel rule and status
/// reading, declared beside the kinds so `drafts.prepare` accepts them.
///
/// | Kind | Classes | Succeeds when | Own failure reasons |
/// |------|---------|---------------|---------------------|
/// | `sync.sendRoomEvent` | `converse` | the outgoing row reaches `sent(event)`, or `event_txn` names the placed event; cancelled with `sync.cancelOutgoing` | `not_permitted` (403) |
/// | `sync.membership` | own values `membership`; values that target another person `moderation` | the store shows the target's (or the user's own) membership the change leads to; the intent succeeds only once it does; its success names the room, the person (the user for an own value) and that membership, `leave` for `forget`; a join with a first message (version 2) succeeds once that message has its event, which its success names | `not_permitted` (403), `person_not_in_conversation` (a 403 kick of someone the store does not show in the room), `first_message_not_sent` (joined, and the join's first message failed or was cancelled or dismissed in Fabric), `invitation_gone` (an agent's refused answer to an invitation, which dismissed it) |
/// | `sync.joinAddress` | `membership` | its kept intent names the room the server joined by the address and the store shows the user joined there | `not_permitted` (403), `address_not_found` (`M_NOT_FOUND`) |
/// | `sync.setState` | `m.room.name`, `m.room.topic`, `m.room.avatar` `roomSettings`; every other type `moderation` | the room's state at the key holds the event the server returned | `not_permitted` (403) |
/// | `sync.markRead` | `converse` | the marker is stored and, for a member, its publishing intent (the command's ID) succeeded | none |
/// | `sync.openDM` | `converse` | its kept intent names the created room (`RoomCreations`) and, with a first message (version 2), that message's send has its event; until then the send's own state (running, waiting, needing the user for its park) | `not_permitted` (403), `first_message_not_sent` (the chat exists and its first message failed or was cancelled or dismissed in Fabric), `person_not_found` (`M_NOT_FOUND` from the person's check, version 3) |
/// | `sync.cancelOutgoing` | `.cancellation` | it is imported and the import cancelled the item | `too_late_to_cancel` (the item may already have been delivered, so it stays and is sent if it was not), `cancel_in_flight` (a request of it was on the wire; asked again once it ended) |
/// | `sync.fillHistory` | `read` (`.localOnly`) | its intent (the command's ID) succeeded: the fill's pages are placed, or the gap was already gone or `unavailable` | none |
///
/// Once a command's intent row is gone, the payload `AgentCommands` kept at import and the end it recorded when the
/// engine deleted the row decide: a cancelled row reads `cancelled`, a failed one (dismissed, discarded or superseded by
/// an own membership change) its failure, and a success the kind's reading over the intent's last state; a kind that
/// makes no intent of the command's ID reads its own data for the payload.
package enum RoomKindRegistrations {
    /// The registrations of DC's room kinds, for a composition's `RegisteredKinds`.
    package static let all: [KindRegistration] = [
        KindRegistration(SendRoomEventCommand.self, intentKinds: [SendRoomEventKind.id]),
        KindRegistration(MembershipCommand.self, intentKinds: [MembershipKind.id]),
        KindRegistration(JoinAddressCommand.self, intentKinds: [JoinAddressKind.id]),
        KindRegistration(SetStateCommand.self, intentKinds: [SetStateKind.id]),
        KindRegistration(MarkReadCommand.self, intentKinds: []),
        KindRegistration(OpenDMCommand.self, intentKinds: [OpenDMKind.id]),
        KindRegistration(CancelOutgoingCommand.self, intentKinds: []),
        KindRegistration(FillHistoryCommand.self, intentKinds: [FillHistoryKind.id]),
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

/// A direct chat Fabric created (agent access 15.8): its room and, when it was created with a first message, the event
/// that message became; no event when it had none or its send failed.
package struct DirectChatSuccess: KindSuccess {
    /// The room.
    package let room: RoomId
    /// The first message's event.
    package let event: EventId?

    /// A success from its parts.
    package init(room: RoomId, event: EventId?) {
        self.room = room
        self.event = event
    }

    /// Decodes `{"room", "event"?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        event = try json["event"].map { member throws(JSONDecodingError) in try EventId(json: member) }
    }

    /// Encodes `{"room", "event"?}`; a chat with no first message encodes as `RoomSuccess` does.
    package func jsonValue() -> JSONValue {
        guard let event else {
            return ["room": room.jsonValue()]
        }
        return ["room": room.jsonValue(), "event": event.jsonValue()]
    }
}

/// A membership change that holds (agent access 6.3): the room, whose membership changed, and the spec's
/// `m.room.member` value it leads to. An own value names the account's own user, read from the store; a targeted value
/// its target. `forget` leads to `leave`, the membership a forgotten room keeps.
package struct MembershipSuccess: KindSuccess {
    /// The room.
    package let room: RoomId
    /// Whose membership changed: the account's own user for an own value, the target for a targeted one.
    package let person: UserId
    /// The membership the change leads to.
    package let membership: ExpectedMembership
    /// The event a join's first message became (`MembershipCommand` version 2); none for any other change.
    package let event: EventId?

    /// A success from its parts.
    package init(room: RoomId, person: UserId, membership: ExpectedMembership, event: EventId? = nil) {
        self.room = room
        self.person = person
        self.membership = membership
        self.event = event
    }

    /// Decodes `{"room", "person", "membership", "event"?}`; a membership the spec does not define is refused.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        person = try json.decode(UserId.self, at: "person")
        guard let membership = ExpectedMembership(wire: try json.decode(String.self, at: "membership")) else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "sync.membership.success.membership")))
        }
        self.membership = membership
        event = try json["event"].map { member throws(JSONDecodingError) in try EventId(json: member) }
    }

    /// Encodes `{"room", "person", "membership", "event"?}`.
    package func jsonValue() -> JSONValue {
        guard let event else {
            return ["room": room.jsonValue(), "person": person.jsonValue(), "membership": .string(membership.wireValue)]
        }
        return ["room": room.jsonValue(), "person": person.jsonValue(), "membership": .string(membership.wireValue), "event": event.jsonValue()]
    }

    /// The same success, its first message sent as `event`.
    func sent(_ event: EventId?) -> MembershipSuccess {
        MembershipSuccess(room: room, person: person, membership: membership, event: event)
    }
}

/// A state event in place: its room, type and key, and the event the server returned for it.
package struct StateSuccess: KindSuccess {
    /// The room.
    package let room: RoomId
    /// The state event type.
    package let eventType: EventType
    /// The state key.
    package let stateKey: StateKey
    /// The event the server returned.
    package let event: EventId

    /// A success from its parts.
    package init(room: RoomId, eventType: EventType, stateKey: StateKey, event: EventId) {
        self.room = room
        self.eventType = eventType
        self.stateKey = stateKey
        self.event = event
    }

    /// Decodes `{"room", "type", "key", "event"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        eventType = try json.decode(EventType.self, at: "type")
        stateKey = StateKey(try json.decode(String.self, at: "key"))
        event = try json.decode(EventId.self, at: "event")
    }

    /// Encodes `{"room", "type", "key", "event"}`.
    package func jsonValue() -> JSONValue {
        ["room": room.jsonValue(), "type": eventType.jsonValue(), "key": .string(stateKey.rawValue), "event": event.jsonValue()]
    }
}

/// The shared parts of the room kinds' registrations.
enum RoomKindDefaults {
    /// The server's refusal of the request (`M_FORBIDDEN`), as each room kind's `not_permitted`.
    static func refused(_ reason: TerminalReason) -> Bool {
        guard case .rejected(let code) = reason else {
            return false
        }
        return code.rawValue == "M_FORBIDDEN"
    }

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
        case .sending, .blocked, .failed, .withdrawn: return .followIntent
        }
    }

    /// The server's 403 is `not_permitted`.
    package static func failure(of reason: TerminalReason, payload: SendRoomEventCommand, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> FailureMeaning
    {
        RoomKindDefaults.refused(reason) ? .registered(failureReasons[0]) : .shared
    }

    /// The sent event: the outgoing row's while it is kept, `event_txn`'s once the event is placed and the row gone.
    package static func reading(
        afterIntentOf command: CommandID, payload: SendRoomEventCommand, after: AfterIntent, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> FinishedReading<RoomEventSuccess> {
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
        case .join:
            let rows = [conversation, PreviewRow(label: "Change", value: .fabric("Join"))]
            guard firstMessage != nil else {
                return CommandPreview(rows: rows, stepLine: .none)
            }
            return CommandPreview(rows: rows + [PreviewRow(label: "Message", value: .messageContent)], stepLine: .none)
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
    /// The server's 403, a targeted person who is not in the conversation, a join's first message that ended without
    /// being sent, an answered invitation that no longer held, and a join's first message withheld from a conversation
    /// that turned out encrypted (`SendConfinement`).
    package static let failureReasons = [
        KindFailureReason(code: "not_permitted", retry: .final, sentence: "The server did not allow this change."),
        KindFailureReason(code: "person_not_in_conversation", retry: .final, sentence: "That person is not in the conversation."),
        KindFailureReason(
            code: "first_message_not_sent", retry: .final,
            sentence: "The conversation was joined, but the message was not sent: it failed, or was cancelled in Fabric. Fabric shows any unsent message in the conversation."),
        KindFailureReason(
            code: "invitation_gone", retry: .final,
            sentence: "The invitation no longer holds at the server, so Fabric removed it from the conversation list."),
        KindFailureReason(
            code: "first_message_withheld", retry: .final,
            sentence: "The invitation was accepted, but the conversation is encrypted and this app isn't allowed encrypted conversations, so the message was not sent."),
    ]
    /// The room's waits.
    package static let waits = RoomKindDefaults.waits
    /// The park of a join's first message's send (the identity gate, the unverified devices), whose sheet opens that send's intent.
    package static let needsUserReasons = [RegisteredNeedsUser.park]
    /// Cancelled only while queued.
    package static let cancelRule = CancelRule.beforeImportOnly

    /// Succeeded once the store shows the membership the change leads to (the target's member event, or the user's own
    /// room row for an own value), whatever the intent's state; otherwise the intent's state decides. A join that carries
    /// a first message (version 2) is the message's operation once the join's own answer was recorded, the step that
    /// queues the message: until then the store may show the user joined (the user's own Accept, another device's, or a
    /// sync that came before the answer) while nothing names the message yet, and the intent's state decides. From then
    /// on it reads as `sync.openDM`'s does: succeeded once the message has its event, waiting, running or needing the
    /// user while its send is, `first_message_not_sent` once it failed or was cancelled or dismissed in Fabric, and
    /// `first_message_withheld` once a confined message met an encrypted room.
    package static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<MembershipSuccess> {
        guard case .found(let payload) = try IntentRecords.payload(of: intent.id, as: MembershipKind.self, in: snapshot),
            try payload.holds(in: snapshot)
        else {
            return .followIntent
        }
        let success = try payload.success(in: snapshot)
        guard let message = payload.firstMessage else {
            return .succeeded(success)
        }
        switch intent.state {
        case .awaitingObservation, .succeeded: break
        case .pending, .parked, .failed, .cancelled: return .followIntent
        }
        switch try FirstMessageSends.reading(of: message, in: snapshot) {
        case .sent(let event): return .succeeded(success.sent(event))
        case .running(let progress): return .running(progress)
        case .waiting(let reason): return .waiting(reason)
        case .needsUser(let reason): return .needsUser(reason)
        case .notSent: return .failed(failureReasons[2])
        case .withheld: return .failed(failureReasons[4])
        }
    }

    /// Its intent succeeds only once the store showed the change (the kind's observation), so a success the engine
    /// deleted holds; the store still showing the membership is not required, since the target may have moved on since.
    /// A join's first message is read as `reading(of:in:)` reads it. The import always makes an intent of the command's
    /// ID, so a command with none names nothing.
    package static func reading(afterIntentOf command: CommandID, payload: MembershipCommand, after: AfterIntent, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<MembershipSuccess>
    {
        guard case .succeeded = after else {
            return .unknown
        }
        let success = try payload.success(in: snapshot)
        guard let message = payload.firstMessage else {
            return .succeeded(success)
        }
        switch try FirstMessageSends.reading(of: message, in: snapshot) {
        case .sent(let event): return .succeeded(success.sent(event))
        case .running, .waiting: return .notYetVisible
        case .needsUser(let reason): return .needsUser(reason)
        case .notSent: return .failed(failureReasons[2])
        case .withheld: return .failed(failureReasons[4])
        }
    }

    /// A refused answer to an invitation whose code says the invitation no longer holds (`invitationGone(by:)`: a decline
    /// the server did not find, an acceptance it refused; the refusals `AgentCommandFailures` dismisses the invitation
    /// for) is `invitation_gone`, from the command and the reason alone, so the sync that later removes the invitation
    /// changes nothing; otherwise the server's 403 is `person_not_in_conversation` for a kick of someone the store does
    /// not show joined, invited or knocking, and `not_permitted` otherwise.
    package static func failure(of reason: TerminalReason, payload: MembershipCommand, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> FailureMeaning
    {
        if case .rejected(let code) = reason, payload.invitationGone(by: code) {
            return .registered(failureReasons[3])
        }
        guard RoomKindDefaults.refused(reason) else {
            return .shared
        }
        guard case .kick(let person) = payload.action else {
            return .registered(failureReasons[0])
        }
        switch try payload.membership(of: person, in: snapshot) {
        case .some(.join), .some(.invite), .some(.knock): return .registered(failureReasons[0])
        case .some(.leave), .some(.ban), .none: return .registered(failureReasons[1])
        }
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
    /// Whether a refusal with `code` says the invitation this change answers no longer holds: a decline answered
    /// `M_NOT_FOUND` or `M_UNKNOWN` (the server forgot the room), an acceptance answered `M_FORBIDDEN` (the invitation
    /// was withdrawn, or the inviting server forgot it). A change that answers no invitation is never one.
    func invitationGone(by code: ErrorCode) -> Bool {
        guard answersInvitation else {
            return false
        }
        switch (action, code.rawValue) {
        case (.leave, "M_NOT_FOUND"), (.leave, "M_UNKNOWN"), (.join, "M_FORBIDDEN"): return true
        case (.leave, _), (.join, _), (.invite, _), (.kick, _), (.ban, _), (.unban, _), (.knock, _), (.forget, _): return false
        }
    }

    /// The membership the change leads to (agent access 6.3): `join`, `leave`, `knock` for the own values (`forget`
    /// keeps `leave`), and the target's `invite`, `leave` (kicked), `ban`, `leave` (unbanned).
    var leadsTo: ExpectedMembership {
        switch action {
        case .join: .join
        case .knock: .knock
        case .leave, .forget: .leave
        case .invite: .invite
        case .kick, .unban: .leave
        case .ban: .ban
        }
    }

    /// The success this change reports once it holds: its target, or for an own value the account's own user, which the
    /// store's binding row names (a store is bound at creation, so an unbound one is a broken invariant).
    func success(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> MembershipSuccess {
        let person: UserId
        switch action {
        case .join, .leave, .knock, .forget:
            guard case .bound(let own) = try IdentityBindingStore.user(in: snapshot) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "identity_binding has no row; an own membership change names no user"))
            }
            person = own
        case .invite(let target), .kick(let target), .ban(let target), .unban(let target):
            person = target
        }
        return MembershipSuccess(room: room, person: person, membership: leadsTo)
    }

    /// Whether the store shows the membership this change leads to: the user's own room row for `join`, `leave` and
    /// `knock`, the target's member event for a targeted value; `forget` has no membership to show.
    func holds(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return false
        }
        switch action {
        case .join, .leave, .knock:
            guard case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot) else {
                return false
            }
            return ExpectedMembership(own: meta.ownMembership) == leadsTo
        case .forget:
            return false
        case .invite(let person), .kick(let person), .ban(let person), .unban(let person):
            return try membership(of: person, in: snapshot) == leadsTo
        }
    }

    /// The membership the store shows for `person` in the command's room; nil when it shows none.
    func membership(of person: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ExpectedMembership? {
        guard case .interned(let nid) = try snapshot.lookup(room), case .interned(let user) = try snapshot.lookup(person),
            let stored = try snapshot.query(MemberMembershipQuery.ofMember, Parameters(nid, user)).first?.membership
        else {
            return nil
        }
        return ExpectedMembership(stored: stored)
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

    /// Succeeded once the room's state at the key holds the event the server returned, whatever the intent's state;
    /// otherwise the intent's state decides.
    package static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<StateSuccess> {
        guard case .found(let payload) = try IntentRecords.payload(of: intent.id, as: SetStateKind.self, in: snapshot), case .event(let event) = payload.sent,
            try payload.command.stateHolds(event, in: snapshot)
        else {
            return .followIntent
        }
        return .succeeded(StateSuccess(room: payload.command.room, eventType: payload.command.eventType, stateKey: payload.command.stateKey, event: event))
    }

    /// A success the engine deleted names the event its last state recorded: the intent succeeds only once the store
    /// holds it, and a later change of the key does not undo that the change was made. The import always makes an intent
    /// of the command's ID, so a command with none names nothing.
    package static func reading(afterIntentOf command: CommandID, payload: SetStateCommand, after: AfterIntent, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<StateSuccess>
    {
        guard case .succeeded(let final) = after, case .found(let state) = final.payload(as: SetStateKind.self), case .event(let event) = state.sent else {
            return .unknown
        }
        return .succeeded(StateSuccess(room: payload.room, eventType: payload.eventType, stateKey: payload.stateKey, event: event))
    }

    /// The server's 403 is `not_permitted`.
    package static func failure(of reason: TerminalReason, payload: SetStateCommand, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> FailureMeaning
    {
        RoomKindDefaults.refused(reason) ? .registered(failureReasons[0]) : .shared
    }

    /// The command's own preview: the intent keeps the command.
    package static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        guard case .found(let payload) = try IntentRecords.payload(of: intent.id, as: SetStateKind.self, in: snapshot) else {
            return .unavailable
        }
        return .preview(payload.command.preview)
    }
}

extension SetStateCommand {
    /// Whether the room's state at this command's key holds `event`.
    func stateHolds(_ event: EventId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try snapshot.lookup(room), case .interned(let reference) = try snapshot.lookup(event),
            let row = try snapshot.query(StateRowQuery.byKey, Parameters(nid, eventType.rawValue, stateKey.rawValue)).first
        else {
            return false
        }
        return row.event == reference.nid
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

    /// The import stored the marker; for a member it also made the publishing intent of the command's ID, whose row
    /// the reader follows while it is live (running, then failed or succeeded). With that intent's success deleted, or
    /// with none made (nothing to publish, or an earlier command's publishing intent already live for the marker), the
    /// marker is stored: succeeded.
    package static func reading(afterIntentOf command: CommandID, payload: MarkReadCommand, after: AfterIntent, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<RoomEventSuccess>
    {
        .succeeded(RoomEventSuccess(room: payload.room, event: payload.event))
    }

    /// No reasons of its own.
    package static func failure(of reason: TerminalReason, payload: MarkReadCommand, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> FailureMeaning
    {
        .shared
    }

    /// Its marker intents do not keep the command.
    package static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        .unavailable
    }
}

extension JoinAddressCommand: RegisteredCommandPayload {
    /// The room the server joined.
    package typealias Success = RoomSuccess

    /// The user's own membership (agent access 4.2).
    package var actionClass: PayloadActionClass {
        .is(.membership)
    }

    /// The address as the program gave it (the command's own content, which the sheet draws as data) and the change,
    /// with Fabric's line that the address has not been looked up: the sheet says what Fabric knows and no more.
    package var preview: CommandPreview {
        CommandPreview(
            rows: [PreviewRow(label: "Address", value: .messageContent), PreviewRow(label: "Change", value: .fabric("Join"))],
            stepLine: .line("Fabric has not looked this address up: the server finds the conversation it names when you allow the join."))
    }

    /// Any context.
    package static let submission = SubmissionRule.anyContext
    /// The agent submits it.
    package static let consent = ConsentRule.agentSubmits
    /// The server's refusal, and an address the server does not know.
    package static let failureReasons = [
        KindFailureReason(code: "not_permitted", retry: .final, sentence: "The server did not allow this join."),
        KindFailureReason(code: "address_not_found", retry: .final, sentence: "The server knows no conversation with this address."),
    ]
    /// The room's waits.
    package static let waits = RoomKindDefaults.waits
    /// None of its own.
    package static let needsUserReasons: [RegisteredNeedsUser] = []
    /// Cancelled only while queued.
    package static let cancelRule = CancelRule.beforeImportOnly

    /// Succeeded once the kept intent names the room the server joined and the store shows the user joined there;
    /// otherwise the intent's state decides.
    package static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<RoomSuccess> {
        guard case .found(let payload) = try IntentRecords.payload(of: intent.id, as: JoinAddressKind.self, in: snapshot), let room = payload.room,
            case .interned(let nid) = try snapshot.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot),
            meta.ownMembership == .joined
        else {
            return .followIntent
        }
        return .succeeded(RoomSuccess(room: room))
    }

    /// The room from the kept intent's final state.
    package static func reading(afterIntentOf command: CommandID, payload: JoinAddressCommand, after: AfterIntent, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<RoomSuccess>
    {
        guard case .succeeded(let final) = after, case .found(let joined) = final.payload(as: JoinAddressKind.self), let room = joined.room else {
            return .unknown
        }
        return .succeeded(RoomSuccess(room: room))
    }

    /// `M_NOT_FOUND` is `address_not_found`; the server's 403 is `not_permitted`.
    package static func failure(of reason: TerminalReason, payload: JoinAddressCommand, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> FailureMeaning
    {
        if case .rejected(let code) = reason, code.rawValue == "M_NOT_FOUND" {
            return .registered(failureReasons[1])
        }
        return RoomKindDefaults.refused(reason) ? .registered(failureReasons[0]) : .shared
    }

    /// The command's own preview, from the kept intent.
    package static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        guard case .found(let payload) = try IntentRecords.payload(of: intent.id, as: JoinAddressKind.self, in: snapshot) else {
            return .unavailable
        }
        return .preview(payload.command.preview)
    }
}

extension OpenDMCommand: RegisteredCommandPayload {
    /// The new room.
    package typealias Success = DirectChatSuccess

    /// Starting a chat with one person is `converse` (agent access 4.2).
    package var actionClass: PayloadActionClass {
        .is(.converse)
    }

    /// The person, and the first message when there is one, so a step sheet shows what will be sent.
    package var preview: CommandPreview {
        let rows = [PreviewRow(label: "Person", value: .person(user)), PreviewRow(label: "Change", value: .fabric("Start a direct chat"))]
        guard firstMessage != nil else {
            return CommandPreview(rows: rows, stepLine: .none)
        }
        return CommandPreview(rows: rows + [PreviewRow(label: "Message", value: .messageContent)], stepLine: .none)
    }

    /// Any context.
    package static let submission = SubmissionRule.anyContext
    /// The agent submits it.
    package static let consent = ConsentRule.agentSubmits
    /// The server's refusal, a first message that ended without being sent, and a person the server says does not exist
    /// (the check a creation that asks it makes after the Allow, `checks_person`).
    package static let failureReasons = [
        KindFailureReason(code: "not_permitted", retry: .final, sentence: "The server did not let you start this chat."),
        KindFailureReason(
            code: "first_message_not_sent", retry: .final,
            sentence: "The chat was created, but its first message was not sent: it failed, or was cancelled in Fabric. Fabric shows any unsent message in the chat."),
        KindFailureReason(code: "person_not_found", retry: .final, sentence: "The server says this person does not exist, so no chat was created."),
    ]
    /// The room's waits.
    package static let waits = RoomKindDefaults.waits
    /// The park of a direct chat's first message's send (the identity gate, the unverified devices), whose sheet opens that send's intent.
    package static let needsUserReasons = [RegisteredNeedsUser.park]
    /// Cancelled only while queued.
    package static let cancelRule = CancelRule.beforeImportOnly

    /// Succeeded once the kept intent names the created room and, for a chat created with a first message (version 2),
    /// that message's send has an event. Until then the operation is the send's: waiting while queued, running while it
    /// uploads or sends, needing the user while the identity gate or the unverified-devices policy holds it (its park
    /// sheet opens the send's intent), so an agent never reads a held message as done and sends it again. A first
    /// message that failed, or that the user cancelled or dismissed, reads `first_message_not_sent`; a failed one the
    /// user retries in Fabric runs again, as a `send_message` send does, and once it is cancelled or dismissed the send's
    /// kept end keeps it `first_message_not_sent` for good, never running again.
    package static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<DirectChatSuccess> {
        guard intent.state == .succeeded, case .known(let room) = try RoomCreations.room(of: intent.id, in: snapshot) else {
            return .followIntent
        }
        guard case .found(let payload) = try IntentRecords.payload(of: intent.id, as: OpenDMKind.self, in: snapshot), let message = payload.firstMessage else {
            return .succeeded(DirectChatSuccess(room: room, event: nil))
        }
        switch try FirstMessageSends.reading(of: message, in: snapshot) {
        case .sent(let event): return .succeeded(DirectChatSuccess(room: room, event: event))
        case .running(let progress): return .running(progress)
        case .waiting(let reason): return .waiting(reason)
        case .needsUser(let reason): return .needsUser(reason)
        case .notSent, .withheld: return .failed(failureReasons[1])
        }
    }

    /// The created room and its first message's event from the kept intent's final state, once the message has one; the
    /// message's own state until then, as `reading(of:in:)` reads it.
    package static func reading(afterIntentOf command: CommandID, payload: OpenDMCommand, after: AfterIntent, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<DirectChatSuccess>
    {
        guard case .succeeded(let final) = after, case .found(let creation) = final.payload(as: OpenDMKind.self), case .created(let room) = creation.stage
        else {
            return .unknown
        }
        guard let message = payload.firstMessage else {
            return .succeeded(DirectChatSuccess(room: room, event: nil))
        }
        switch try FirstMessageSends.reading(of: message, in: snapshot) {
        case .sent(let event): return .succeeded(DirectChatSuccess(room: room, event: event))
        case .running, .waiting: return .notYetVisible
        case .needsUser(let reason): return .needsUser(reason)
        case .notSent, .withheld: return .failed(failureReasons[1])
        }
    }

    /// `M_NOT_FOUND` from a creation that checks its person is `person_not_found`; the server's 403 is `not_permitted`.
    package static func failure(of reason: TerminalReason, payload: OpenDMCommand, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> FailureMeaning
    {
        if payload.checksPerson, case .rejected(let code) = reason, code.rawValue == "M_NOT_FOUND" {
            return .registered(failureReasons[2])
        }
        return RoomKindDefaults.refused(reason) ? .registered(failureReasons[0]) : .shared
    }

    /// The person, from the creation intent's direct-chat purpose (the intent keeps the request it built, whose
    /// purpose names the person).
    package static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        guard case .found(let payload) = try IntentRecords.payload(of: intent.id, as: OpenDMKind.self, in: snapshot) else {
            return .unavailable
        }
        switch payload.purpose {
        case .direct(let user): return .preview(OpenDMCommand(user: user, firstMessage: payload.firstMessage, checksPerson: payload.checksInvitee).preview)
        case .room, .roomInSpace, .verificationRequest: return .unavailable
        }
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
    /// The message may already have been delivered, so the cancel came too late: the message stays and is sent if it
    /// was not (`too_late_to_cancel`).
    package static let tooLate = KindFailureReason(
        code: "too_late_to_cancel", retry: .final,
        sentence: "This message may already have been delivered, so it can no longer be cancelled. If it was not delivered, Fabric will still send it. Call get_operation for its state.")
    /// A request of the message was on the wire when the cancel arrived, nothing of it having left before: the cancel
    /// may succeed once that request ended, which the agent's cancel route waits for and asks again.
    package static let inFlight = KindFailureReason(
        code: "cancel_in_flight", retry: .mayRetry,
        sentence: "A request of this message was being sent when the cancel arrived. Ask again in a moment.")
    /// A cancel that came too late, and one that met a request on the wire.
    package static let failureReasons: [KindFailureReason] = [tooLate, inFlight]
    /// It never waits.
    package static let waits: [RegisteredWait] = []
    /// It is never cancelled.
    package static let cancelRule = CancelRule.beforeImportOnly

    /// It creates no intent.
    package static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<RoomSuccess> {
        .followIntent
    }

    /// The import cancelled the item (the send's own status reads `cancelled`): imported is succeeded. An import that
    /// declined ends failed (`failure(of:)`), which the kept row records, so this reading is never asked then.
    package static func reading(
        afterIntentOf command: CommandID, payload: CancelOutgoingCommand, after: AfterIntent, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> FinishedReading<RoomSuccess> {
        .succeeded(RoomSuccess(room: payload.room))
    }

    /// Its import declines with `preconditionFailed` when the item may already have been delivered (`tooLate`), and with
    /// `concurrentEditing` when a request of the item was on the wire (`inFlight`).
    package static func failure(of reason: TerminalReason, payload: CancelOutgoingCommand, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> FailureMeaning
    {
        switch reason {
        case .preconditionFailed: .registered(tooLate)
        case .concurrentEditing: .registered(inFlight)
        case .rejected, .gaveUp, .cancelled, .localFault, .notPermittedByServer, .notConfirmed: .shared
        }
    }

    /// It creates no intent.
    package static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        .unavailable
    }
}

extension FillHistoryCommand: RegisteredCommandPayload {
    /// The room whose history was filled.
    package typealias Success = RoomSuccess

    /// Placing older history changes nothing for anyone else: `read` (agent access 4.2).
    package var actionClass: PayloadActionClass {
        .is(.read)
    }

    /// The conversation whose older messages are loaded.
    package var preview: CommandPreview {
        CommandPreview(rows: [PreviewRow(label: "Conversation", value: .conversation(room)), PreviewRow(label: "Change", value: .fabric("Load older messages"))], stepLine: .none)
    }

    /// Only `QueryContext.local`, at read scope.
    package static let submission = SubmissionRule.localOnly
    /// The agent submits it.
    package static let consent = ConsentRule.agentSubmits
    /// None of its own: a history the server will not give reads as the gap's `unavailable`, not a failure.
    package static let failureReasons: [KindFailureReason] = []
    /// The room's waits.
    package static let waits = RoomKindDefaults.waits
    /// Cancelled only while queued.
    package static let cancelRule = CancelRule.beforeImportOnly

    /// Its intent's state decides while it runs.
    package static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<RoomSuccess> {
        .followIntent
    }

    /// The import always makes an intent of the command's ID, which the engine deletes at success: a deleted success is
    /// the fill done, and no intent names nothing.
    package static func reading(afterIntentOf command: CommandID, payload: FillHistoryCommand, after: AfterIntent, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<RoomSuccess>
    {
        switch after {
        case .succeeded: .succeeded(RoomSuccess(room: payload.room))
        case .noIntent: .unknown
        }
    }

    /// No reasons of its own.
    package static func failure(of reason: TerminalReason, payload: FillHistoryCommand, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> FailureMeaning
    {
        .shared
    }

    /// The conversation, from the intent's kept command.
    package static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup {
        guard case .found(let payload) = try IntentRecords.payload(of: intent.id, as: FillHistoryKind.self, in: snapshot) else {
            return .unavailable
        }
        return .preview(payload.command.preview)
    }
}
