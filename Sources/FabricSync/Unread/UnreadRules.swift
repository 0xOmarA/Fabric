internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricPush
internal import FabricStore

/// The one unread classification (DC 11.2, 20.5 `oneImplementationPerConcern`): counts, the room list, PN's
/// ledger and receipt targeting all ask `counts(_:in:)` through FabricPush's `Notability.classify`, so the
/// count and the notification of an event come from one evaluation with one context (PN 1.6.3).
///
/// An encrypted event is classified by its decrypted type and content when the plaintext source has them,
/// and by its envelope otherwise (the envelope rule, attack R1-B13): it then counts, its push decision is the
/// envelope's, and it is flagged undecryptable so the count says notify and highlight may be higher.
///
/// Before evaluating push rules the function drops, from the columns alone, the events `Notability` can
/// only call not counting (own and ignored senders, redacted events, state other than the tombstone, and
/// relation-only types), so busy rooms full of reactions cost no JSON parsing. A malformed event, kept inert with its
/// raw bytes (DC 6.4 "Item isolation"), never counts either: its content broke its type's grammar, so it is no
/// message anyone sent to be read. An `m.server_notice` message
/// outside the server-notices room is dropped too: clients must ignore it (spec `server_notices.md`), the
/// timeline hides it and the ledger never presents it, so it may not leave the room unread (DC 9.9, U4).
struct UnreadRules: Sendable {
    /// The room the events belong to.
    let room: RoomId
    /// The account's user, when interned.
    let own: UserNid?
    /// The push rules and ignored users.
    let account: AccountCountingFacts
    /// The room's push context.
    let push: UnreadPushContext
    /// Whether the room is the server-notices room, which decides whether its server notices count.
    let serverNotices: ServerNoticeRoom
    /// Decrypted payloads of encrypted events.
    let plaintext: any RelationPlaintextSource

    /// Types that never count whatever the rules say (PN 1.6.3), checked before any parsing.
    private static let neverCounting: Set<String> = [
        "m.reaction", "m.room.redaction", "m.receipt", "m.call.answer", "m.call.hangup", "m.call.candidates",
        "m.call.negotiate", "m.call.select_answer", "m.call.reject",
    ]
    /// The one counting state event type.
    private static let tombstone = "m.room.tombstone"

    /// The classification of `room`'s events for `account` (`own` when interned), reading the room's push
    /// context; `presence` is the room's metadata as the caller read it.
    static func prepare<Store: UnreadReading & ~Copyable>(
        room: RoomNid, roomId: RoomId, account: UserId, own: UserNid?, presence: RoomPresence, facts: AccountCountingFacts,
        plaintext: any RelationPlaintextSource, in store: borrowing Store
    ) throws(StoreFailure) -> UnreadRules {
        let push = try UnreadPushContext.read(room: room, account: account, own: own, presence: presence, in: store)
        return UnreadRules(
            room: roomId, own: own, account: facts, push: push, serverNotices: try ServerNoticeRoom.of(room, in: store), plaintext: plaintext)
    }

    /// Whether the placed `event` counts, and what its decision adds when it does.
    func counts<Store: UnreadReading & ~Copyable>(_ event: ScopeEvent, in store: borrowing Store) throws(StoreFailure) -> EventCount {
        try counts(event.countable, in: store)
    }

    /// Whether `event` counts, and what its decision adds when it does: the one decision counts, PN's ledger and the
    /// timeline's mention mark (`EventHighlights`) share.
    func counts<Store: UnreadReading & ~Copyable>(_ event: CountableEvent, in store: borrowing Store) throws(StoreFailure) -> EventCount {
        guard event.decode != .malformed, event.sender != own, !account.ignoredNids.contains(event.sender), event.redaction == .none,
            event.category == .message || event.type == Self.tombstone, !Self.neverCounting.contains(event.type)
        else {
            return .notCounted
        }
        guard let envelope = try? JSONDocument.parse(event.raw).root else {
            return .notCounted
        }
        guard let pushable = try pushable(event, envelope: envelope, in: store) else {
            return .notCounted
        }
        let notability = Notability.classify(
            pushable.event, state: .intact, rules: account.rules, context: push.context(sender: pushable.event.sender),
            ignored: account.ignored)
        switch notability.unread {
        case .doesNotCount:
            return .notCounted
        case .counts:
            let presentation: NotifyPresentation? =
                switch notability.push {
                case .notify(let presentation), .undetermined(_, .notify(let presentation)): presentation
                case .silent, .undetermined(_, .silent): nil
                }
            return .counted(
                CountedEvent(
                    notify: presentation == nil ? .silent : .notifies,
                    highlight: presentation?.highlight == .highlight ? .highlights : .plain, decryption: pushable.decryption))
        }
    }

    /// The event as the evaluator reads it: decrypted when the payload is available, the envelope otherwise;
    /// `nil` for an event that does not parse or that the room ignores (a server notice outside the notices room).
    private func pushable<Store: UnreadReading & ~Copyable>(_ event: CountableEvent, envelope: JSONView, in store: borrowing Store)
        throws(StoreFailure) -> PushableRead?
    {
        guard event.type == EventTypeNames.encrypted else {
            guard !serverNotices.ignores(type: event.type, content: envelope["content"]) else {
                return nil
            }
            return (try? PushableEvent(clear: envelope, room: room)).map { PushableRead(event: $0, decryption: .readable) }
        }
        switch try store.plaintext(of: event.nid, from: plaintext) {
        case .decrypted(let payload):
            let bytes = Array("{\"type\":".utf8) + JSONValue.string(payload.type).encoded() + Array(",\"content\":".utf8)
                + payload.content.bytes + Array("}".utf8)
            guard let view = try? JSONDocument.parse(bytes).root, !serverNotices.ignores(type: payload.type, content: view["content"]),
                let decrypted = try? PushableEvent(decrypted: view, envelope: envelope, room: room)
            else {
                return nil
            }
            return PushableRead(event: decrypted, decryption: .readable)
        case .notDecrypted:
            return (try? PushableEvent(undecryptable: envelope, room: room)).map { PushableRead(event: $0, decryption: .undecryptable) }
        }
    }
}

/// The columns of an event the classification reads, wherever the event sits.
struct CountableEvent: Sendable {
    /// The event.
    let nid: EventNid
    /// The sender.
    let sender: UserNid
    /// The outer type.
    let type: String
    /// Message or state.
    let category: StoredEventCategory
    /// Whether the stored bytes are the redacted form.
    let redaction: RedactionState
    /// The stored bytes.
    let raw: [UInt8]
    /// How far the stored event decoded.
    let decode: DecodeOutcome
}

extension ScopeEvent {
    /// The columns the classification reads.
    var countable: CountableEvent {
        CountableEvent(nid: nid, sender: sender, type: type, category: category, redaction: redaction, raw: raw, decode: decode)
    }
}

/// Whether an event counts.
enum EventCount: Sendable, Equatable {
    /// It counts, with what it adds.
    case counted(CountedEvent)
    /// It does not count.
    case notCounted
}

/// An event ready for the evaluator, with how it was read.
private struct PushableRead {
    /// The event.
    let event: PushableEvent
    /// Clear or decrypted, or the envelope of an undecryptable event.
    let decryption: DecryptionEffect
}

/// The account-wide inputs of classification: push rules and ignored users, read once per transaction.
struct AccountCountingFacts: Sendable {
    /// The user's push rules (the spec defaults while `m.push_rules` is absent or undecodable).
    let rules: PushRuleset
    /// Ignored users, by ID for the evaluator.
    let ignored: IgnoredUsers
    /// Ignored users, by integer for the column check.
    let ignoredNids: Set<UserNid>

    /// Reads the facts for `account`.
    static func read<Store: UnreadReading & ~Copyable>(account: UserId, in store: borrowing Store) throws(StoreFailure)
        -> AccountCountingFacts
    {
        let rules = try store.query(AccountDataQuery.ofKey, Parameters(AccountDataScopeKind.global, Int64(-1), "m.push_rules")).first
            .flatMap { row in
                (try? RawJSON(bytes: row).document().root).flatMap { try? EventContentView($0) }
                    .flatMap { try? PushRulesetDefinition.global(of: $0) }
            }
            .map { PushRuleset($0, ownUserId: account) } ?? PushRuleset.specDefaults(for: account)
        let ignored = try store.query(IgnoredUsersQuery.all, NoBindings())
        return AccountCountingFacts(
            rules: rules, ignored: IgnoredUsers(users: Set(ignored.map(\.user))), ignoredNids: Set(ignored.map(\.nid)))
    }
}

/// Reads one account-data document's content bytes.
enum AccountDataQuery: StoreQuery {
    /// By key.
    case ofKey

    /// Scope, room placeholder or room, type.
    typealias Bindings = Parameters<AccountDataScopeKind, Int64, String>
    /// The content bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT content FROM account_data WHERE scope = ?1 AND room_nid = ?2 AND type = ?3" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per transaction that counts.
    var heat: StatementHeat { .hot }
}

/// Reads the ignored users.
enum IgnoredUsersQuery: StoreQuery {
    /// Every ignored user.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One user.
    typealias Row = IgnoredUserRow

    /// The SQL.
    var sql: StaticString { "SELECT i.user_nid, u.user_id FROM ignored_user AS i JOIN user_ref AS u ON u.user_nid = i.user_nid" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One ignored user.
struct IgnoredUserRow: Sendable, SQLRowDecodable {
    /// The integer.
    let nid: UserNid
    /// The ID.
    let user: UserId

    /// Decodes `user_nid, user_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        nid = try UserNid(row: row, column: 0)
        let text = try row.text(1)
        do {
            user = try UserId(text)
        } catch {
            throw row.failure(1, .outOfRange)
        }
    }
}
