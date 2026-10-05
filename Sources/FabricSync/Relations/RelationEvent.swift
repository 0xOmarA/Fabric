internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// One stored event as the relations formulas read it: the `event` row with its ID from `event_ref`, and the
/// link its stored bytes carry (DC 3.3, 8.1).
///
/// The link is read from `raw`, the exact stored bytes (the redacted form once the event is redacted), so
/// every formula that needs it derives the same answer from primary data in `apply`, `rebuild` and `digest`.
struct RelationEvent: Sendable {
    /// The event's integer.
    let nid: EventNid
    /// The event ID, for edit selection's tie-break and for change-feed scopes.
    let id: EventId
    /// The room the event is stored in.
    let room: RoomNid
    /// The sender.
    let sender: UserNid
    /// The outer type (`m.room.encrypted` until EI decrypts).
    let type: String
    /// Whether the envelope has a `state_key`.
    let category: StoredEventCategory
    /// `origin_server_ts`, used only for edit selection (D20) and poll folds.
    let originTimestamp: Int64
    /// Whether `raw` holds the redacted form.
    let redaction: StoredRedaction
    /// The exact stored bytes.
    let raw: [UInt8]
    /// The commit that first stored the event.
    let firstCommit: Int64
    /// Whether the event has entered its room's timeline, which makes it one of the index's inputs (DC 8.1).
    let entry: TimelineEntry
    /// The relation or redaction target the stored bytes name.
    let link: EventLink
    /// The cleartext `content` object of `raw`, when it parses.
    let content: ParsedContent

    /// An event from its stored columns; the link and content are read from `raw` once.
    init(
        nid: EventNid, id: EventId, room: RoomNid, sender: UserNid, type: String, category: StoredEventCategory,
        originTimestamp: Int64, redaction: StoredRedaction, raw: [UInt8], firstCommit: Int64, entry: TimelineEntry
    ) {
        self.nid = nid
        self.id = id
        self.room = room
        self.sender = sender
        self.type = type
        self.category = category
        self.originTimestamp = originTimestamp
        self.redaction = redaction
        self.raw = raw
        self.firstCommit = firstCommit
        self.entry = entry
        let document = try? JSONDocument.parse(raw)
        content = ParsedContent(document: document)
        link = EventLink.read(type: type, document: document)
    }

    /// Whether the outer type says the content is a Megolm payload.
    var isEncrypted: Bool { type == EventTypeNames.encrypted }

    /// The event when it is one of the index's inputs: an event that has entered its room's timeline (DC 8.1).
    /// Only inputs have a relation row, a thread assignment and an effective content pointer; a state event
    /// that only a state block carried gets them once it enters the timeline. `apply`, `rebuild`, the chunked
    /// rebuild and the digest all select inputs through this one definition.
    var asInput: RelationEvent? {
        switch entry {
        case .entered: self
        case .stateOnly: nil
        }
    }
}

/// Whether an envelope carries a `state_key`.
enum StoredEventCategory: Sendable, Equatable {
    /// A message event.
    case message
    /// A state event.
    case state
}

/// Whether an event's stored bytes are its redacted form (`event.redaction`, `redacted_by`).
enum StoredRedaction: Sendable, Equatable {
    /// Not redacted.
    case none
    /// Redacted by this redaction event.
    case redacted(by: EventNid)
}

/// The event a stored event points at, if any.
enum EventLink: Sendable, Equatable {
    /// No readable relation and not a redaction.
    case none
    /// A typed relation from the cleartext `m.relates_to` (a rich reply alone has no relation type).
    case relation(EventRelation)
    /// An `m.room.redaction` naming its target.
    case redacts(EventId)

    /// The link of an event of `type` whose stored bytes parsed to `document`.
    ///
    /// A redaction's target is read from the top level first and then from `content`: servers copy
    /// `redacts` both ways when serving (spec v11 "Moving the `redacts` property"), so either place names the
    /// same event and the room version need not be known here. A malformed `m.relates_to` is ignored as a
    /// whole (spec "Relationships which don't match the schema ... are simply ignored").
    static func read(type: String, document: JSONDocument?) -> EventLink {
        guard let root = document?.root else {
            return .none
        }
        if type == EventTypeNames.redaction {
            let target = [root["redacts"], root["content"]?["redacts"]].lazy.compactMap { view in
                view.flatMap { try? EventId(json: $0) }
            }.first
            return target.map(EventLink.redacts) ?? .none
        }
        guard let contentView = root["content"], let content = try? EventContentView(contentView),
            case .present(let relatesTo) = RelatesTo.read(from: content), let relation = relatesTo.relation
        else {
            return .none
        }
        return .relation(relation)
    }
}

/// The cleartext `content` object of a stored event.
struct ParsedContent: Sendable {
    /// The parsed event, when the bytes parse.
    private let document: JSONDocument?

    /// Wraps a parsed event.
    init(document: JSONDocument?) {
        self.document = document
    }

    /// The `content` object, when the event parses and has one.
    var view: JSONView? {
        guard let content = document?.root["content"], content.kind == .object else {
            return nil
        }
        return content
    }

    /// The bundled aggregations of the stored bytes (`unsigned.m.relations`), when present and readable.
    var bundled: BundledAggregations? {
        guard let unsigned = document?.root["unsigned"], let relations = unsigned["m.relations"] else {
            return nil
        }
        return try? BundledAggregations(json: relations)
    }
}

/// The event types the relations index treats specially.
enum EventTypeNames {
    /// `m.room.encrypted`.
    static let encrypted = "m.room.encrypted"
    /// `m.room.redaction`.
    static let redaction = "m.room.redaction"
}

extension RelationEvent: SQLRowDecodable {
    /// Decodes `event_nid, event_id, room_nid, sender_nid, type, state_key, origin_ts, redaction, redacted_by,
    /// raw, first_commit, timeline_entry`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let idText = try row.text(1)
        guard let id = try? EventId(idText) else {
            throw row.failure(1, .outOfRange)
        }
        let redaction: StoredRedaction =
            switch try row.code(RedactionState.self, 7) {
            case .none: .none
            case .redacted: .redacted(by: try RelationColumns.event(row, 8))
            }
        self.init(
            nid: try RelationColumns.event(row, 0), id: id, room: try RelationColumns.room(row, 2),
            sender: try RelationColumns.user(row, 3), type: try row.text(4),
            category: try row.optionalText(5) == nil ? .message : .state, originTimestamp: try row.int64(6),
            redaction: redaction, raw: try row.blob(9), firstCommit: try row.int64(10),
            entry: try row.code(TimelineEntry.self, 11))
    }
}

/// Reading interned integers from columns, with a non-positive value reported as `corruptRow(.outOfRange)`.
enum RelationColumns {
    /// The event integer at `index`.
    static func event(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> EventNid {
        try interned(row, index)
    }

    /// The room integer at `index`.
    static func room(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> RoomNid {
        try interned(row, index)
    }

    /// The user integer at `index`.
    static func user(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> UserNid {
        try interned(row, index)
    }

    /// The event integer at `index`, or `nil` for a column whose absence is certain.
    static func optionalEvent(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> EventNid? {
        guard let raw = try row.optionalInt64(index) else {
            return nil
        }
        do {
            return try EventNid(raw)
        } catch {
            throw row.failure(index, .outOfRange)
        }
    }

    /// The interned integer of any kind at `index`.
    private static func interned<Kind: InternedKind>(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure)
        -> InternedID<Kind>
    {
        let raw = try row.int64(index)
        do {
            return try InternedID(raw)
        } catch {
            throw row.failure(index, .outOfRange)
        }
    }
}
