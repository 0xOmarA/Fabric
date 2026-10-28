package import FabricCore
internal import FabricJSON
package import FabricStore

/// Whether the account's push rules highlight each event of one room, for views that mark mentions of the user
/// (DESIGN C6, owner decision 16, answers 6 and 17; A123).
///
/// It asks the one unread classification (`UnreadRules`, DC 11.2) that the counts and PN's ledger use, with the same
/// push rules, room context and decrypted payloads, so a timeline's mention mark, "mentions you" and the Mentions
/// list's highlight records hold the same messages. The account's own messages, ignored senders, redacted and
/// malformed events never highlight. Prepared once per read: the rules and the room's push context are read once,
/// then each event costs one evaluation.
///
/// ```swift
/// let highlights = try EventHighlights.prepare(room: room, account: me, in: snapshot)
/// let mark = try highlights.highlight(of: event, in: snapshot)
/// ```
package struct EventHighlights: Sendable {
    /// The classification, absent when the store has never seen the room.
    private let rules: UnreadRules?

    /// Reads the account's push rules and `room`'s push context for `account`.
    package static func prepare(room: RoomId, account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> EventHighlights {
        guard case .interned(let nid) = try snapshot.lookup(room) else {
            return EventHighlights(rules: nil)
        }
        let own: UserNid? =
            switch try snapshot.lookup(account) {
            case .interned(let user): user
            case .notInterned: nil
            }
        let facts = try AccountCountingFacts.read(account: account, in: snapshot)
        let rules = try UnreadRules.prepare(
            room: nid, roomId: room, account: account, own: own, presence: try RoomMetaStore.presence(of: nid, in: snapshot), facts: facts,
            plaintext: DecryptedRelationPlaintext(), in: snapshot)
        return EventHighlights(rules: rules)
    }

    /// Whether the push rules highlight `event`: its decision under the rules notifies with the `highlight` tweak.
    package func highlight(of event: HighlightCandidate, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> EventHighlight {
        guard let rules, case .interned(let sender) = try snapshot.lookup(event.sender) else {
            return .notHighlighted
        }
        let countable = CountableEvent(
            nid: event.nid, sender: sender, type: event.type.rawValue, category: Self.category(of: event.raw), redaction: event.redaction,
            raw: event.raw, decode: event.decode)
        guard case .counted(let counted) = try rules.counts(countable, in: snapshot), counted.highlight == .highlights else {
            return .notHighlighted
        }
        return .highlighted
    }

    /// Whether the stored envelope is a state event (it has a `state_key`).
    private static func category(of raw: [UInt8]) -> StoredEventCategory {
        guard let document = try? JSONDocument.parse(raw), (try? document.root.member("state_key")) != nil else {
            return .message
        }
        return .state
    }
}

/// The stored columns of an event whose highlight is asked for.
package struct HighlightCandidate: Sendable {
    /// The event's integer.
    package let nid: EventNid
    /// The sender.
    package let sender: UserId
    /// The outer type.
    package let type: EventType
    /// Whether the stored bytes are the redacted form.
    package let redaction: RedactionState
    /// How far the stored envelope decoded.
    package let decode: DecodeOutcome
    /// The stored bytes.
    package let raw: [UInt8]

    /// A candidate from its columns.
    package init(nid: EventNid, sender: UserId, type: EventType, redaction: RedactionState, decode: DecodeOutcome, raw: [UInt8]) {
        self.nid = nid
        self.sender = sender
        self.type = type
        self.redaction = redaction
        self.decode = decode
        self.raw = raw
    }
}

/// Whether the push rules highlight an event.
package enum EventHighlight: Sendable, Hashable {
    /// A rule with the `highlight` tweak matched and the event counts.
    case highlighted
    /// It did not, or the event never counts (the account's own, an ignored sender's, redacted, malformed).
    case notHighlighted
}
