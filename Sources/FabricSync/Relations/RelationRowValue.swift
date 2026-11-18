internal import FabricCore
package import FabricStore

/// One `event_relation` row as a value: what the formula computes and what a stored row decodes to, so the
/// two compare directly (DC 3.5, 8.1).
///
/// The persisted `CHECK`s (`key` present iff annotation, `validity_reason` present iff invalid) are encoded
/// in the enums, so no value of this type can violate them.
struct RelationRowValue: Sendable, Equatable {
    /// The event carrying `m.relates_to`.
    let relating: EventNid
    /// The relating event's room.
    let room: RoomNid
    /// The related event.
    let target: RelationTargetKey
    /// The relation type, with the annotation key for `m.annotation`.
    let kind: RelationRowKind
    /// `rel_type` exactly as sent.
    let rawType: String
    /// The relating event's sender.
    let sender: UserNid
    /// Whether the relation counts.
    let validity: RelationRowValidity
    /// The relating event's `origin_server_ts`, used only for edit selection (D20).
    let orderTimestamp: Int64

    /// The target's integer; every written row has one.
    var targetNid: EventNid? {
        switch target {
        case .interned(let nid): nid
        case .notInterned: nil
        }
    }

    /// Whether the row is a valid relation of `kind`'s type.
    func isValid(_ type: FabricStore.RelationType) -> Bool {
        validity == .valid && kind.code == type
    }

    /// The `rel_type`s whose event changes another event and shows nothing of its own: a reaction, an edit, a reference
    /// (a poll response or end, a verification step). Removed, such an event still shows nothing (owner report R19 of
    /// 2026-11-17: a removed reaction was drawn as a deleted message).
    static let changesAnotherTypes: Set<String> = ["m.annotation", "m.replace", "m.reference"]

    /// The row of a redacted event whose redacted form carries no relation any more, from what its relation was when the
    /// redaction was applied (`redacted_relation`, primary data written by `RedactionCascade`): the redaction stripped the
    /// cleartext `m.relates_to` (an encrypted event's envelope keeps none), yet the event was a reaction, an edit or a
    /// reference and must not come back as a deleted message (owner report R19). A removal removes: the row says only
    /// that the event was a relation and its type (`unknown` with `raw_rel_type`), what the timeline needs to leave it
    /// out; no key, no content, not the message the relation named (its target is the redaction that removed it) and no
    /// time (`order_ts` 0); its sender is the event's own, which the redacted event keeps in its envelope.
    static func removed(_ event: RelationEvent, rawType: String, redaction: EventNid) -> RelationRowValue {
        RelationRowValue(
            relating: event.nid, room: event.room, target: .interned(redaction), kind: .unknown, rawType: rawType, sender: event.sender,
            validity: .redacted, orderTimestamp: 0)
    }
}

/// A relation target as a row names it.
enum RelationTargetKey: Sendable, Hashable {
    /// The target's integer.
    case interned(EventNid)
    /// A snapshot without the target's integer (digests only, see `RelationTargetReference`).
    case notInterned(EventId)
}

/// The relation type of a row, with the key an annotation carries.
enum RelationRowKind: Sendable, Equatable {
    /// `m.replace`.
    case replace
    /// `m.annotation` with its key.
    case annotation(AnnotationKey)
    /// `m.thread`.
    case thread
    /// `m.reference`.
    case reference
    /// Another `rel_type`, kept in `raw_rel_type`.
    case unknown

    /// The persisted code.
    var code: FabricStore.RelationType {
        switch self {
        case .replace: .replace
        case .annotation: .annotation
        case .thread: .thread
        case .reference: .reference
        case .unknown: .unknown
        }
    }

    /// The key as sent, present iff annotation.
    var sentKey: String? {
        switch self {
        case .annotation(let key): key.sent
        case .replace, .thread, .reference, .unknown: nil
        }
    }

    /// The grouping key, present iff annotation.
    var normalizedKey: String? {
        switch self {
        case .annotation(let key): key.normalized
        case .replace, .thread, .reference, .unknown: nil
        }
    }
}

/// Whether a relation counts (DC 8.2).
package enum RelationRowValidity: Sendable, Equatable {
    /// It counts.
    case valid
    /// It is ignored, for this reason.
    case invalid(RelationInvalidReason)
    /// The relating event is redacted and its redacted form still carries the relation.
    case redacted
    /// An encrypted `m.replace` whose payload has not decrypted.
    case pendingDecryption

    /// The persisted code.
    var code: RelationValidity {
        switch self {
        case .valid: .valid
        case .invalid: .invalid
        case .redacted: .redacted
        case .pendingDecryption: .pendingDecryption
        }
    }

    /// The reason, present iff invalid.
    var reason: RelationInvalidReason? {
        switch self {
        case .invalid(let reason): reason
        case .valid, .redacted, .pendingDecryption: nil
        }
    }
}

/// `event_relation.validity_reason`: why a relation is ignored (DC 8.2, spec validity rules). Codes are
/// append-only.
package enum RelationInvalidReason: Int64, PersistedCode, CaseIterable {
    /// The target is stored in, or was first named from, another room.
    case crossRoom = 1
    /// An `m.replace` whose original is not stored: its validity cannot be decided yet.
    case targetNotStored = 2
    /// An `m.replace` from another sender than the original's.
    case senderMismatch = 3
    /// An `m.replace` of another event type (outer type, and decrypted type when both are decrypted).
    case typeMismatch = 4
    /// An `m.replace` where the edit or the original has a `state_key`.
    case stateEvent = 5
    /// An `m.replace` of an event that is itself an `m.replace`.
    case targetIsReplacement = 6
    /// An `m.replace` whose content (decrypted, if encrypted) has no `m.new_content` object.
    case missingNewContent = 7
    /// An `m.annotation` of an annotation or a replacement (spec "Event annotations").
    case targetIsRelation = 8
    /// An `m.thread` whose root is a state event.
    case targetIsStateEvent = 9
}

extension RelationRowValue: SQLRowDecodable {
    /// Decodes `relating_nid, room_nid, target_nid, rel_type, raw_rel_type, sender_nid, key, key_norm,
    /// validity, validity_reason, order_ts`; a half-present annotation key or invalidity reason is
    /// `corruptRow(.missingColumn)`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        relating = try RelationColumns.event(row, 0)
        room = try RelationColumns.room(row, 1)
        target = .interned(try RelationColumns.event(row, 2))
        let sentKey = try row.optionalText(6)
        let normalizedKey = try row.optionalText(7)
        kind =
            switch (try row.code(FabricStore.RelationType.self, 3), sentKey, normalizedKey) {
            case (.annotation, .some(let sent), .some(let normalized)):
                .annotation(AnnotationKey(sent: sent, normalized: normalized))
            case (.annotation, _, _): throw row.failure(6, .missingColumn)
            case (.replace, _, _): .replace
            case (.thread, _, _): .thread
            case (.reference, _, _): .reference
            case (.unknown, _, _): .unknown
            }
        rawType = try row.text(4)
        sender = try RelationColumns.user(row, 5)
        validity =
            switch try row.code(RelationValidity.self, 8) {
            case .valid: .valid
            case .invalid: .invalid(try Self.reason(row))
            case .redacted: .redacted
            case .pendingDecryption: .pendingDecryption
            }
        orderTimestamp = try row.int64(10)
    }

    /// The invalidity reason in column 9, which an invalid row must carry with a known code.
    private static func reason(_ row: borrowing RowCursor) throws(StoreFailure) -> RelationInvalidReason {
        guard let raw = try row.optionalInt64(9) else {
            throw row.failure(9, .missingColumn)
        }
        guard let reason = RelationInvalidReason(rawValue: raw) else {
            throw row.failure(9, .unknownCode(raw))
        }
        return reason
    }
}
