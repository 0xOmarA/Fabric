package import FabricE2EE
package import FabricJSON
internal import FabricRichText
package import FabricStore

/// The facts of an event the index counts.
package struct CountedEvent: Sendable, Equatable {
    package let event: EventNid
    /// The room it is stored in.
    package let room: RoomNid
    /// `event_effective.content_version`, which the stored document records.
    package let version: [UInt8]
    /// `origin_server_ts`, for the document key.
    package let originTimestamp: Int64
}

/// What the index does with one event (DC 14.2).
package enum SearchClassification: Sendable, Equatable {
    /// Not covered: a state event, an edit, a redacted event, another type, an encrypted event that decrypted to
    /// another type, or an event the relations index has not given an effective content yet.
    case notCounted
    /// Covered but without text: malformed, or no text after projection.
    case unindexable(CountedEvent)
    /// Encrypted and not readable yet.
    case waiting(CountedEvent)
    /// Covered with this effective plain text, making a document of `kind`.
    case indexable(CountedEvent, text: String, kind: SearchDocumentKind)

    /// The standing the event takes once the classification is applied in full.
    var standing: SearchStanding {
        switch self {
        case .notCounted: .notCounted
        case .unindexable: .unindexable
        case .waiting: .waitingForKeys
        case .indexable: .indexed
        }
    }

    /// The event's facts, when it is counted.
    package var counted: CountedEvent? {
        switch self {
        case .notCounted: nil
        case .unindexable(let event), .waiting(let event), .indexable(let event, _, _): event
        }
    }
}

/// Decides what one stored event contributes to the index, from primary data and the relations index's
/// effective content pointer (DC 14.2), through the same code in `apply`, `rebuild`, the job and the audit.
///
/// Indexed: placed or unplaced stored events of type `m.room.message` (every msgtype), `m.sticker`,
/// `m.poll.start` (either spelling), and `m.room.encrypted` once it decrypted to one of these. The text is the
/// effective content's (the winning valid edit's `m.new_content`, DC 8.3); the edit events themselves, state
/// events and redacted events are not counted; malformed events count as unindexable.
package struct SearchClassifier: Sendable {
    /// The indexable event types (DC 14.2).
    package static let indexableTypes: Set<String> = ["m.room.message", "m.sticker", "m.poll.start", "org.matrix.msc3381.poll.start"]
    /// The outer type of an encrypted event.
    package static let encryptedType = "m.room.encrypted"

    /// The decrypted payloads.
    package let plaintext: any EventPlaintextSource

    /// A classifier over `plaintext`'s decrypted payloads.
    package init(plaintext: any EventPlaintextSource) {
        self.plaintext = plaintext
    }

    /// The classification of `event` as `store` sees it.
    package func classify<Store: ReadableTransaction & ~Copyable>(_ event: EventNid, in store: borrowing Store) throws(StoreFailure)
        -> SearchClassification
    {
        guard let stored = try store.query(StoredSearchEventQuery.byNid, event).first else {
            return .notCounted
        }
        return try classify(event, stored: stored, content: stored.cleartext, in: store).classification
    }

    /// Classify a row already read in this snapshot. The writer also needs the original readable content
    /// for message kinds. Reuse it so indexing a message never decrypts it a second time for its type.
    package func classify<Store: ReadableTransaction & ~Copyable>(
        _ event: EventNid, stored: StoredSearchEvent, content: @autoclosure () -> JSONView?, in store: borrowing Store
    ) throws(StoreFailure) -> (classification: SearchClassification, original: JSONView?) {
        guard !stored.isState,
            stored.entry == .entered, stored.redaction == .none,
            case .present(let version, let edit) = stored.effective,
            Self.indexableTypes.contains(stored.type) || stored.type == Self.encryptedType
        else {
            return (.notCounted, nil)
        }
        let counted = CountedEvent(event: event, room: stored.room, version: version, originTimestamp: stored.originTimestamp)
        guard stored.decode != .malformed, let cleartext = content(), cleartext.kind == .object else {
            return (.unindexable(counted), nil)
        }
        let relation = ClearRelation(cleartext)
        guard relation != .replacement else {
            return (.notCounted, nil)
        }
        let read = try readable(event, type: stored.type, cleartext: cleartext, in: store)
        guard case .readable(let type, let content) = read else {
            if case .neverReadable = read {
                return (.unindexable(counted), nil)
            }
            return (.waiting(counted), nil)
        }
        guard Self.indexableTypes.contains(type) else {
            return (.notCounted, nil)
        }
        let effective = try editedContent(edit, in: store) ?? content
        let reply: ReplyRelation = edit == nil && relation == .reply ? .reply : .standalone
        switch SearchTextExtraction.text(type: type, content: effective, reply: reply) {
        case .text(let text, let kind): return (.indexable(counted, text: text, kind: kind), content)
        case .noText: return (.unindexable(counted), nil)
        }
    }

    /// The readable type and content of an event: its own for a cleartext event, the decrypted payload's for an
    /// encrypted one.
    private func readable<Store: ReadableTransaction & ~Copyable>(
        _ event: EventNid, type: String, cleartext: JSONView, in store: borrowing Store
    ) throws(StoreFailure) -> ReadableContent {
        guard type == Self.encryptedType else {
            return .readable(type: type, content: cleartext)
        }
        switch try plaintext.plaintext(of: event, in: store) {
        case .decrypted(let payload):
            let inner = payload.type
            let content = payload.content
            guard let view = try? content.document().root, view.kind == .object else {
                return .readable(type: inner, content: nil)
            }
            return .readable(type: inner, content: view)
        case .waiting, .malformedPayload:
            return .waiting
        case .neverReadable:
            return .neverReadable
        }
    }

    /// The `m.new_content` of the winning edit, when the event is edited and the edit is readable.
    private func editedContent<Store: ReadableTransaction & ~Copyable>(_ edit: EventNid?, in store: borrowing Store) throws(StoreFailure)
        -> JSONView?
    {
        guard let edit, let stored = try store.query(EventSQL.editByNid, edit).first,
            let cleartext = try? JSONDocument.parse(stored.raw).root["content"],
            case .readable(_, let content?) = try readable(edit, type: stored.type, cleartext: cleartext, in: store),
            let replacement = content["m.new_content"], replacement.kind == .object
        else {
            return nil
        }
        return replacement
    }
}

/// The readable content of an event.
private enum ReadableContent {
    /// Readable; `content` is nil when a decrypted payload's content is not an object.
    case readable(type: String, content: JSONView?)
    /// Encrypted and not decrypted.
    case waiting
    /// Encrypted, and no key will ever decrypt it.
    case neverReadable
}

/// The relation the cleartext `m.relates_to` declares, as far as search cares (the spec keeps it outside the
/// encrypted payload, EI S7).
private enum ClearRelation: Equatable {
    /// `rel_type: m.replace`: an edit, never indexed itself.
    case replacement
    /// A rich reply: its body's fallback is stripped.
    case reply
    /// Anything else.
    case other

    /// The relation of a cleartext content object.
    init(_ content: JSONView) {
        let relatesTo = content["m.relates_to"]
        if (try? relatesTo?["rel_type"]?.string()) == "m.replace" {
            self = .replacement
        } else if relatesTo?["m.in_reply_to"]?.kind == .object {
            self = .reply
        } else {
            self = .other
        }
    }
}
