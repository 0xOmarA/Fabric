internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// The per-key formulas of the relations index with the reads they share during one run (DC 4.1, 8).
///
/// `apply` and `rebuild` (and the audit's `digest`) call exactly these functions, so the incremental result
/// and the rebuild from primary data cannot drift apart by construction; `incrementalRelationsEqualRebuild`
/// checks it. The formulas are split by output across files: the relation row (this file), the thread
/// assignment, the effective content, the reaction aggregates and the thread summary.
///
/// One value lives for one projection run: it caches stored events and decrypted payloads read so far,
/// which cannot change while a projection runs (a projection never writes primary data).
struct RelationFormulas {
    /// How deep an inherited thread assignment is followed (reaction to an edit of a reply is depth 2);
    /// deeper chains, which real clients never build, are assigned to `main`.
    static let inheritanceDepth = 8

    /// The decrypted payloads of encrypted events.
    let plaintextSource: any RelationPlaintextSource
    /// Stored events read so far, present or absent.
    private var events: [EventNid: CachedEvent] = [:]
    /// Decrypted payloads read so far.
    private var plaintexts: [EventNid: RelationPlaintext] = [:]

    /// Formulas reading decrypted payloads from `plaintextSource`, with `preloaded` events already known.
    init(plaintextSource: any RelationPlaintextSource, preloaded: [RelationEvent] = []) {
        self.plaintextSource = plaintextSource
        events = Dictionary(preloaded.map { ($0.nid, CachedEvent.stored($0)) }, uniquingKeysWith: { first, _ in first })
    }

    /// The stored event `nid`, or `nil` when the store holds no `event` row for it.
    mutating func event<Store: RelationsReading & ~Copyable>(_ nid: EventNid, in store: borrowing Store)
        throws(StoreFailure) -> RelationEvent?
    {
        switch events[nid] {
        case .stored(let event):
            return event
        case .notStored:
            return nil
        case .none:
            let found = try store.query(RelationEventQuery.byNid, nid).first
            events[nid] = found.map(CachedEvent.stored) ?? .notStored
            return found
        }
    }

    /// The decrypted payload of `event`; an event that is not encrypted has none to read.
    mutating func plaintext<Store: RelationsReading & ~Copyable>(of event: RelationEvent, in store: borrowing Store)
        throws(StoreFailure) -> RelationPlaintext
    {
        if let known = plaintexts[event.nid] {
            return known
        }
        let read = try store.plaintext(of: event.nid, from: plaintextSource)
        plaintexts[event.nid] = read
        return read
    }

    /// The relation row of `event`, or `nil` when its stored bytes carry no typed relation and it is no redacted event
    /// whose relation `redacted_relation` records (DC 8.1, 8.2).
    mutating func row<Store: RelationsReading & ~Copyable>(for event: RelationEvent, in store: borrowing Store)
        throws(StoreFailure) -> RelationRowValue?
    {
        guard case .relation(let relation) = event.link else {
            guard case .redacted(let redaction) = event.redaction, let rawType = try store.query(RedactedRelationQuery.ofEvent, event.nid).first else {
                return nil
            }
            return RelationRowValue.removed(event, rawType: rawType, redaction: redaction)
        }
        let reference = try store.target(relation.target, from: event.room)
        return RelationRowValue(
            relating: event.nid, room: event.room, target: reference.key, kind: Self.kind(of: relation),
            rawType: relation.type.wireValue, sender: event.sender,
            validity: try validity(of: event, relation: relation, reference: reference, in: store),
            orderTimestamp: event.originTimestamp)
    }

    /// Whether `event`'s relation counts (DC 8.2 and the spec's validity rules).
    private mutating func validity<Store: RelationsReading & ~Copyable>(
        of event: RelationEvent, relation: EventRelation, reference: RelationTargetReference, in store: borrowing Store
    ) throws(StoreFailure) -> RelationRowValidity {
        if case .redacted = event.redaction {
            return .redacted
        }
        let original: RelationEvent?
        switch reference {
        case .interned(let target):
            original = try self.event(target.nid, in: store)
            if (original?.room ?? target.container) != event.room {
                return .invalid(.crossRoom)
            }
        case .notInterned:
            original = nil
        }
        switch relation {
        case .replace:
            return try replacementValidity(of: event, original: original, in: store)
        case .annotation:
            switch original?.link {
            case .relation(.annotation(_, _))?, .relation(.replace(_))?: return .invalid(.targetIsRelation)
            case .relation?, .redacts?, EventLink.none?, nil: return .valid
            }
        case .thread:
            return original?.category == .state ? .invalid(.targetIsStateEvent) : .valid
        case .reference, .unknown:
            return .valid
        }
    }

    /// The spec's validity of a replacement (event_replacements.md "Validity of replacement events", D20).
    private mutating func replacementValidity<Store: RelationsReading & ~Copyable>(
        of event: RelationEvent, original: RelationEvent?, in store: borrowing Store
    ) throws(StoreFailure) -> RelationRowValidity {
        guard let original else {
            return .invalid(.targetNotStored)
        }
        if event.category == .state || original.category == .state {
            return .invalid(.stateEvent)
        }
        if event.sender != original.sender {
            return .invalid(.senderMismatch)
        }
        if !event.type.utf8.elementsEqual(original.type.utf8) {
            return .invalid(.typeMismatch)
        }
        if case .relation(.replace(_)) = original.link {
            return .invalid(.targetIsReplacement)
        }
        guard event.isEncrypted else {
            return event.content.view?["m.new_content"]?.kind == .object ? .valid : .invalid(.missingNewContent)
        }
        guard case .decrypted(let payload) = try plaintext(of: event, in: store) else {
            return .pendingDecryption
        }
        if original.isEncrypted, case .decrypted(let originalPayload) = try plaintext(of: original, in: store),
            !originalPayload.type.utf8.elementsEqual(payload.type.utf8)
        {
            return .invalid(.typeMismatch)
        }
        let newContent = (try? payload.content.document())?.root["m.new_content"]
        return newContent?.kind == .object ? .valid : .invalid(.missingNewContent)
    }

    /// The row kind of a relation.
    private static func kind(of relation: EventRelation) -> RelationRowKind {
        switch relation {
        case .annotation(_, let key): .annotation(AnnotationKey(sent: key))
        case .replace: .replace
        case .thread: .thread
        case .reference: .reference
        case .unknown: .unknown
        }
    }
}

/// A stored event as the cache remembers it.
private enum CachedEvent: Sendable {
    /// The store holds the event.
    case stored(RelationEvent)
    /// The store holds no `event` row for it.
    case notStored
}

extension RelationTargetReference {
    /// The key a row stores for the target.
    var key: RelationTargetKey {
        switch self {
        case .interned(let reference): .interned(reference.nid)
        case .notInterned(let id): .notInterned(id)
        }
    }
}
