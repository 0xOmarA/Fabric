package import FabricCore
package import FabricJSON

/// The `m.relates_to` object of an event's content as the relations index reads it: at most one typed
/// relation plus an optional rich reply (DC 8; spec "Forming relationships between events",
/// `m.relates_to.yaml`).
///
/// There is one decoder of `m.relates_to`: `RelatesToContent`, the content-side view every content type
/// exposes. This model is a strict reading derived from that value, not a second parser, so the relations
/// index and the content view can never classify the same bytes differently. Two readings exist because the
/// spec asks for two behaviours: a content view keeps a mistyped member and shows the rest (it must re-encode
/// an edit or forward unchanged), while a relation missing or mistyping a property the relation needs is
/// ignored as a whole ("Relationships which don't match the schema ... are simply ignored"), which
/// `read(from:)` reports as `invalid`. Whenever this reading accepts a relation, its `relation.type` and
/// `relation.target` are exactly `content.relationType` and `content.eventId`.
///
/// Read only from the cleartext content (an encrypted payload's copy is ignored, spec warning). Unmodelled
/// keys stay in `content.extensions`, so a relation Fabric re-encodes keeps them (backbone 8.3).
///
/// ```swift
/// if case .present(let relatesTo) = RelatesTo.read(from: event.content),
///    case .annotation(let target, let key) = relatesTo.relation { ... }
/// ```
package struct RelatesTo: Sendable, Equatable {
    /// The content-side reading this model is derived from; it is also what `jsonValue()` encodes.
    package let content: RelatesToContent
    /// The typed relation, when `rel_type` is present.
    package let relation: EventRelation?
    /// `m.in_reply_to.event_id`, the rich-reply target (no `rel_type` of its own). `present` exactly when
    /// `content.inReplyTo` is set; `invalid` keeps an unreadable reply object's bytes and reason.
    package let inReplyTo: HintField<EventId>

    /// A relation Fabric creates; its content carries exactly the members the relation and reply need.
    package init(relation: EventRelation?, inReplyTo: EventId?, extensions: JSONObject = JSONObject()) {
        self.relation = relation
        self.inReplyTo = inReplyTo.map(HintField.present) ?? .absent
        content = RelatesToContent(
            relationType: relation?.type,
            eventId: relation?.target,
            key: relation?.annotationKey,
            inReplyTo: inReplyTo.map { InReplyTo(eventId: $0) },
            isFallingBack: relation?.fallingBackFlag,
            extensions: extensions)
    }

    /// The `m.relates_to` of `content`: absent, present, or invalid (ignored by every consumer).
    package static func read(from content: EventContentView) -> HintField<RelatesTo> {
        HintField.read("m.relates_to", of: content.view)
    }
}

/// `m.relates_to` decodes through `RelatesToContent` and encodes the same value.
extension RelatesTo: JSONCodable {
    /// Decodes an `m.relates_to` object with `RelatesToContent`, then requires every property the stated
    /// relation needs. A member the content reader set aside (absent, `null` or of the wrong type) is decoded
    /// strictly only to name the failure.
    package init(json: JSONView) throws(JSONDecodingError) {
        content = try RelatesToContent(json: json)
        relation = try EventRelation.strict(of: content, in: json)
        inReplyTo =
            content.inReplyTo.map { .present($0.eventId) }
            ?? HintField.read("m.in_reply_to", of: json) { view throws(JSONDecodingError) in
                try InReplyTo(json: view).eventId
            }
    }

    /// The object, encoded by `RelatesToContent`.
    package func jsonValue() -> JSONValue {
        content.jsonValue()
    }
}

/// A typed relation (`rel_type` and `event_id`, plus the type's own keys).
package enum EventRelation: Sendable, Equatable {
    /// `m.annotation` with its required `key`.
    case annotation(target: EventId, key: String)
    /// `m.replace`: an edit of `target`.
    case replace(target: EventId)
    /// `m.reference`.
    case reference(target: EventId)
    /// `m.thread`: a reply in the thread of `root`.
    case thread(root: EventId, fallback: ThreadReplyFallback)
    /// A relation type Fabric does not model, verbatim.
    case unknown(type: String, target: EventId)

    /// The relation `content` states, or `nil` without `rel_type`. Each property comes from `content`; when
    /// the content reader set a needed member aside, the strict decode of that member throws its failure.
    static func strict(of content: RelatesToContent, in json: JSONView) throws(JSONDecodingError) -> EventRelation? {
        guard let type = try Self.optional(content.relationType, at: "rel_type", in: json) else {
            return nil
        }
        let target = try Self.required(content.eventId, at: "event_id", in: json)
        switch type {
        case .annotation:
            return .annotation(target: target, key: try Self.required(content.key, at: "key", in: json))
        case .replace:
            return .replace(target: target)
        case .reference:
            return .reference(target: target)
        case .thread:
            let fallback: ThreadReplyFallback =
                switch try Self.optional(content.isFallingBack, at: "is_falling_back", in: json) {
                case .some(true): .fallingBack
                case .some(false): .notFallingBack(.explicit)
                case .none: .notFallingBack(.omitted)
                }
            return .thread(root: target, fallback: fallback)
        case .unknown(let name):
            return .unknown(type: name, target: target)
        }
    }

    /// The relation's type.
    package var type: RelationType {
        switch self {
        case .annotation: .annotation
        case .replace: .replace
        case .reference: .reference
        case .thread: .thread
        case .unknown(let name, _): .unknown(name)
        }
    }

    /// The related (parent) event.
    package var target: EventId {
        switch self {
        case .annotation(let target, _), .replace(let target), .reference(let target), .thread(let target, _),
            .unknown(_, let target):
            target
        }
    }

    /// The annotation `key`, which only `m.annotation` carries.
    var annotationKey: String? {
        switch self {
        case .annotation(_, let key): key
        case .replace, .reference, .thread, .unknown: nil
        }
    }

    /// The `is_falling_back` value to write: stated for a thread whose flag was stated, otherwise absent.
    var fallingBackFlag: Bool? {
        switch self {
        case .thread(_, .fallingBack): true
        case .thread(_, .notFallingBack(.explicit)): false
        case .thread(_, .notFallingBack(.omitted)), .annotation, .replace, .reference, .unknown: nil
        }
    }

    /// A member the relation needs: the content's reading, or the strict decode of `key`, which throws why
    /// the content reader set it aside.
    private static func required<Value: JSONDecodable>(
        _ read: Value?, at key: JSONKey, in json: JSONView
    ) throws(JSONDecodingError) -> Value {
        guard let read else {
            return try json.decode(Value.self, at: key)
        }
        return read
    }

    /// A member the relation may omit: the content's reading, or `nil` when `key` is absent, or the strict
    /// decode of `key`, which throws why the content reader set a present member aside.
    private static func optional<Value: JSONDecodable>(
        _ read: Value?, at key: JSONKey, in json: JSONView
    ) throws(JSONDecodingError) -> Value? {
        guard let read else {
            return try json.decodeIfPresent(Value.self, at: key)
        }
        return read
    }
}

/// Whether a thread reply's `m.in_reply_to` is only a fallback for clients without threads (spec
/// "Threading", `is_falling_back`).
package enum ThreadReplyFallback: Sendable, Equatable {
    /// `is_falling_back: true`: the reply target is a fallback, not a real reply.
    case fallingBack
    /// A real reply, or no reply: `is_falling_back` false, stated or omitted.
    case notFallingBack(FlagForm)
}

/// Whether a flag with a default was written out or left to its default, so it re-encodes as received.
package enum FlagForm: Sendable, Equatable {
    /// The key was present.
    case explicit
    /// The key was absent.
    case omitted
}
