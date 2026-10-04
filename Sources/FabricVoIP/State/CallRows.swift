internal import FabricCore
internal import FabricProtocol
internal import FabricStore

/// One `call_event` row: a stored settling event of a call, with the facts the reduction reads.
struct CallEventRow: Sendable, Hashable {
    /// The event.
    let event: EventNid
    /// The room it was stored in.
    let room: RoomNid
    /// The call it belongs to.
    let call: CallID
    /// What it says.
    let fact: CallEventFact
    /// Its sender.
    let sender: UserNid
    /// Its `party_id`, absent for version 0 events.
    let party: CallPartyID?
    /// Its `origin_server_ts`, the reduction's order with the event integer as tie-break.
    let originTimestamp: Int64

    /// The call this row belongs to.
    var slot: CallSlot { CallSlot(room: room, call: call) }

    /// Whether `self` comes before `other` in reduction order.
    func precedes(_ other: CallEventRow) -> Bool {
        originTimestamp == other.originTimestamp ? event < other.event : originTimestamp < other.originTimestamp
    }
}

/// What a settling event says, as `call_event.kind` and `detail` persist it.
enum CallEventFact: Sendable, Hashable {
    /// `m.call.invite`.
    case invite
    /// `m.call.answer`.
    case answer
    /// `m.call.select_answer` naming this party.
    case selectAnswer(CallPartyID)
    /// `m.call.reject`.
    case reject
    /// `m.call.hangup` with this reason.
    case hangup(CallHangupReason)

    /// The fact a decoded signal records, or `nil` for signals that settle nothing (candidates, negotiation,
    /// stream metadata).
    init?(_ kind: CallSignalKind) {
        switch kind {
        case .invite: self = .invite
        case .answer: self = .answer
        case .selectAnswer(let party): self = .selectAnswer(party)
        case .reject: self = .reject
        case .hangup(let reason): self = .hangup(reason)
        case .candidates, .negotiate, .streamMetadataChanged: return nil
        }
    }

    /// The persisted kind.
    var kind: CallEventKind {
        switch self {
        case .invite: .invite
        case .answer: .answer
        case .selectAnswer: .selectAnswer
        case .reject: .reject
        case .hangup: .hangup
        }
    }

    /// The persisted detail, present for select_answer and hangup.
    var detail: String? {
        switch self {
        case .selectAnswer(let party): party.rawValue
        case .hangup(let reason): reason.wireValue
        case .invite, .answer, .reject: nil
        }
    }
}

/// A call within the store: its room's integer and its ID.
struct CallSlot: Sendable, Hashable, Comparable {
    /// The room.
    let room: RoomNid
    /// The call.
    let call: CallID

    /// Orders by room, then call ID.
    static func < (lhs: CallSlot, rhs: CallSlot) -> Bool {
        lhs.room == rhs.room ? lhs.call < rhs.call : lhs.room < rhs.room
    }
}

/// One `call` row with Swift types.
struct CallRow: Sendable, Equatable {
    /// The call.
    let slot: CallSlot
    /// Incoming or outgoing.
    let direction: CallDirection
    /// The caller.
    let caller: UserNid
    /// The caller's party, absent for version 0 invites.
    let callerParty: CallPartyID?
    /// The invite event.
    let invite: EventNid
    /// Who the invite is for.
    let invitee: InviteeScope
    /// Voice or video.
    let media: CallMedia
    /// The declared lifetime in milliseconds.
    let lifetimeMilliseconds: Int64
    /// The invite's `origin_server_ts`.
    let originTimestamp: Int64
    /// The clamped age at receipt in milliseconds, absent when the server omitted it.
    let ageMilliseconds: Int64?
    /// The protocol generation of the invite.
    let level: CallProtocolLevel
    /// The settlement.
    let phase: CallRecordPhase
    /// Who answered.
    let answer: AnswerState
}

/// One stored event as the projection reads it from `event`.
struct StoredEventRow: Sendable {
    /// Its room.
    let room: RoomNid
    /// Its sender.
    let sender: UserNid
    /// Its type.
    let type: String
    /// Its `origin_server_ts`.
    let originTimestamp: Int64
    /// The stored bytes (the redacted form once redacted).
    let raw: [UInt8]
}

extension CallEventRow: SQLRowDecodable {
    /// Decodes `event_nid, room_nid, call_id, kind, sender_nid, party, origin_ts, detail`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try EventNid(row: row)
        room = try CallColumns.room(row, 1)
        call = try CallColumns.call(row, 2)
        let detail = try row.optionalText(7)
        switch (try row.code(CallEventKind.self, 3), detail) {
        case (.invite, .none): fact = .invite
        case (.answer, .none): fact = .answer
        case (.reject, .none): fact = .reject
        case (.selectAnswer, .some(let party)): fact = .selectAnswer(try CallColumns.party(party, row, 7))
        case (.hangup, .some(let reason)): fact = .hangup(CallHangupReason(wireValue: reason))
        case (.invite, .some), (.answer, .some), (.reject, .some), (.selectAnswer, .none), (.hangup, .none):
            throw row.failure(7, .outOfRange)
        }
        sender = try CallColumns.user(row, 4)
        party = try row.optionalText(5).map { text throws(StoreFailure) in try CallColumns.party(text, row, 5) }
        originTimestamp = try row.int64(6)
    }
}

extension CallRow: SQLRowDecodable {
    /// Decodes the columns of `call` in table order.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        slot = CallSlot(room: try CallColumns.room(row, 0), call: try CallColumns.call(row, 1))
        direction = try row.code(CallDirection.self, 2)
        caller = try CallColumns.user(row, 3)
        callerParty = try row.optionalText(4).map { text throws(StoreFailure) in try CallColumns.party(text, row, 4) }
        invite = try CallColumns.event(row, 5)
        invitee = try row.code(InviteeScope.self, 6)
        media = try row.code(CallMedia.self, 7)
        lifetimeMilliseconds = try row.int64(8)
        originTimestamp = try row.int64(9)
        ageMilliseconds = try row.optionalInt64(10)
        level =
            switch try row.code(CallLevelCode.self, 11) {
            case .legacy: .legacy
            case .current: .current
            }
        let reason = try row.optionalText(13)
        phase =
            switch (try row.code(CallRecordPhaseCode.self, 12), reason) {
            case (.invited, .none): .invited
            case (.answered, .none): .answered
            case (.rejected, .none): .rejected
            case (.hungUp, .some(let reason)): .hungUp(CallHangupReason(wireValue: reason))
            case (.otherPartyLeft, .none): .otherPartyLeft
            case (.otherAnswerSelected, .none): .otherAnswerSelected
            case (.hungUp, .none), (.invited, .some), (.answered, .some), (.rejected, .some), (.otherPartyLeft, .some),
                (.otherAnswerSelected, .some):
                throw row.failure(13, .outOfRange)
            }
        let answerParty = try row.optionalText(15).map { text throws(StoreFailure) in try CallColumns.party(text, row, 15) }
        answer =
            switch (try row.code(AnswerOriginCode.self, 14), answerParty) {
            case (.none, .none): .none
            case (.ownUser, let party): .answered(.ownUser, party: party)
            case (.otherUser, let party): .answered(.otherUser, party: party)
            case (.none, .some): throw row.failure(15, .outOfRange)
            }
    }
}

extension StoredEventRow: SQLRowDecodable {
    /// Decodes `room_nid, sender_nid, type, origin_ts, raw`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try CallColumns.room(row, 0)
        sender = try CallColumns.user(row, 1)
        type = try row.text(2)
        originTimestamp = try row.int64(3)
        raw = try row.blob(4)
    }
}

/// The persisted forms of the call columns.
extension CallRow {
    /// The `level` code.
    var levelCode: CallLevelCode {
        switch level {
        case .legacy: .legacy
        case .current: .current
        }
    }

    /// The `answer_origin` code.
    var answerOrigin: AnswerOriginCode {
        switch answer {
        case .none: .none
        case .answered(.ownUser, _): .ownUser
        case .answered(.otherUser, _): .otherUser
        }
    }

    /// The `answer_party` text.
    var answerParty: String? {
        switch answer {
        case .none: nil
        case .answered(_, let party): party?.rawValue
        }
    }
}

/// Column decoders shared by the call rows.
enum CallColumns {
    /// A room integer.
    static func room(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> RoomNid {
        try interned(row.int64(index), row, index)
    }

    /// A user integer.
    static func user(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> UserNid {
        try interned(row.int64(index), row, index)
    }

    /// An event integer.
    static func event(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> EventNid {
        try interned(row.int64(index), row, index)
    }

    /// A call ID.
    static func call(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> CallID {
        let text = try row.text(index)
        do {
            return try CallID(text)
        } catch {
            throw row.failure(index, .outOfRange)
        }
    }

    /// A party ID read from `text`.
    static func party(_ text: String, _ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> CallPartyID {
        do {
            return try CallPartyID(text)
        } catch {
            throw row.failure(index, .outOfRange)
        }
    }

    /// An interned integer.
    private static func interned<Kind: InternedKind>(_ value: Int64, _ row: borrowing RowCursor, _ index: Int32)
        throws(StoreFailure) -> InternedID<Kind>
    {
        do {
            return try InternedID<Kind>(value)
        } catch {
            throw row.failure(index, .outOfRange)
        }
    }
}
