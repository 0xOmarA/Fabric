package import FabricCore
package import FabricJSON

/// The `m.relates_to` object of an event's content: at most one typed relation plus an optional rich reply
/// (spec "Forming relationships between events", `m.relates_to.yaml`; DC 8).
///
/// Read only from the cleartext content (an encrypted payload's copy is ignored, spec warning). A relation
/// missing a required property makes the whole object `invalid` and is ignored (spec: "Relationships which
/// don't match the schema ... are simply ignored"). Unmodelled keys stay in `extensions`, so a relation
/// Fabric re-encodes (an edit of a reply, a forwarded event) keeps them (backbone 8.3).
///
/// ```swift
/// if case .present(let relatesTo) = RelatesTo.read(from: event.content),
///    case .annotation(let target, let key) = relatesTo.relation { ... }
/// ```
package struct RelatesTo: Sendable, Equatable {
    /// The typed relation, when `rel_type` is present.
    package let relation: EventRelation?
    /// `m.in_reply_to.event_id`, the rich-reply target (no `rel_type` of its own).
    package let inReplyTo: HintField<EventId>
    /// Members of `m.relates_to` this model does not interpret, in order.
    package let extensions: JSONObject

    /// A relation Fabric creates.
    package init(relation: EventRelation?, inReplyTo: EventId?, extensions: JSONObject = JSONObject()) {
        self.relation = relation
        self.inReplyTo = inReplyTo.map(HintField.present) ?? .absent
        self.extensions = extensions
    }

    /// The `m.relates_to` of `content`: absent, present, or invalid (ignored by every consumer).
    package static func read(from content: EventContentView) -> HintField<RelatesTo> {
        HintField.read("m.relates_to", of: content.view)
    }

    /// The keys this model interprets.
    static let modelledKeys: Set<JSONKey> = ["rel_type", "event_id", "key", "is_falling_back", "m.in_reply_to"]
}

/// `m.relates_to` decodes from and encodes to its object.
extension RelatesTo: JSONCodable {
    /// Decodes an `m.relates_to` object.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard json.kind == .object else {
            throw JSONDecodingError(.typeMismatch(expected: .object, found: json.kind))
        }
        try json.requireMaterialisable()
        relation = try json.decodeIfPresent(RelationKind.self, at: "rel_type").map { type throws(JSONDecodingError) in
            try EventRelation(type: type, in: json)
        }
        inReplyTo = HintField.read("m.in_reply_to", of: json) { view throws(JSONDecodingError) in
            try view.decode(EventId.self, at: "event_id")
        }
        extensions = try JSONObject.unmodelled(in: json, except: Self.modelledKeys)
    }

    /// The object: the relation's keys, the reply, then the extensions.
    package func jsonValue() -> JSONValue {
        var object = JSONObject()
        if let relation {
            object["rel_type"] = relation.type.jsonValue()
            object["event_id"] = relation.target.jsonValue()
            switch relation {
            case .annotation(_, let key):
                object["key"] = .string(key)
            case .thread(_, .fallingBack):
                object["is_falling_back"] = true
            case .thread(_, .notFallingBack(let form)):
                switch form {
                case .explicit: object["is_falling_back"] = false
                case .omitted: break
                }
            case .replace, .reference, .unknown:
                break
            }
        }
        switch inReplyTo {
        case .present(let target):
            object["m.in_reply_to"] = ["event_id": target.jsonValue()]
        case .invalid(let raw, _):
            object["m.in_reply_to"] = JSONValue.reparsed(raw)
        case .absent:
            break
        }
        for member in extensions.members {
            object[member.key] = member.value
        }
        return .object(object)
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

    /// Decodes the relation of `type` from the `m.relates_to` object `json`.
    init(type: RelationKind, in json: JSONView) throws(JSONDecodingError) {
        let target = try json.decode(EventId.self, at: "event_id")
        switch type {
        case .annotation:
            self = .annotation(target: target, key: try json.decode(String.self, at: "key"))
        case .replace:
            self = .replace(target: target)
        case .reference:
            self = .reference(target: target)
        case .thread:
            let fallback: ThreadReplyFallback =
                switch try json.decodeIfPresent(Bool.self, at: "is_falling_back") {
                case .some(true): .fallingBack
                case .some(false): .notFallingBack(.explicit)
                case .none: .notFallingBack(.omitted)
                }
            self = .thread(root: target, fallback: fallback)
        case .unknown(let name):
            self = .unknown(type: name, target: target)
        }
    }

    /// The relation's type.
    package var type: RelationKind {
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
