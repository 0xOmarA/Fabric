internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import Synchronization

/// The dirty marks of one `UnreadCounts.apply`, grouped by room (DC 4.1, 4.3).
///
/// Room and thread scopes say which rooms to look at; event scopes say which events changed. Account scopes
/// matter only for push rules (DC 4.2 "Account-scope changes"): other account marks (global account data,
/// own membership at `.account`) always come with the room marks that matter.
struct CountMarks: Sendable {
    /// Marks per room.
    private(set) var rooms: [RoomId: RoomMarks] = [:]
    /// Whether push rules changed.
    private(set) var rules: RuleChange = .unchanged

    /// Groups the marks of `dirty`.
    init(_ dirty: DirtySet) {
        for kind in UnreadCounts.inputs {
            for scope in dirty.scopes(of: kind) {
                record(kind, scope)
            }
        }
    }

    /// Records one mark.
    private mutating func record(_ kind: InputKind, _ scope: DirtyScope) {
        switch scope {
        case .room(let room):
            rooms[room, default: RoomMarks()].roomKinds.insert(kind)
        case .event(let room, let event):
            rooms[room, default: RoomMarks()].events[kind, default: []].insert(event)
        case .thread(let room, let root):
            if kind == .receipts {
                rooms[room, default: RoomMarks()].receiptThreads.insert(root)
            }
        case .account:
            if kind == .pushRules {
                rules = .changed
            }
        case .user:
            break
        }
    }
}

/// Whether push rules changed in a transaction.
enum RuleChange: Sendable, Equatable {
    /// `m.push_rules` was written.
    case changed
    /// It was not.
    case unchanged
}

/// The marks of one room.
struct RoomMarks: Sendable {
    /// Inputs marked at the room scope.
    fileprivate(set) var roomKinds: Set<InputKind> = []
    /// Events marked, per input.
    fileprivate(set) var events: [InputKind: Set<EventId>] = [:]
    /// Threads whose own receipts changed.
    fileprivate(set) var receiptThreads: Set<EventId> = []

    /// Events stored, placed or moved.
    var timelineEvents: Set<EventId> { events[.timeline] ?? [] }
    /// Events whose decryption result or redaction state changed.
    var changedEvents: Set<EventId> { (events[.decryption] ?? []).union(events[.redactions] ?? []) }
    /// Events whose relation outputs changed.
    var relationEvents: Set<EventId> { events[.relations] ?? [] }

    /// The room-level treatment of the marks. Writers of decryption results, redactions and relation rows mark
    /// the room beside each event (DC 4.3), so a room mark of those inputs is coarse only when no event of the
    /// same input is marked (a relations rebuild, a whole-room re-decryption).
    var levels: Set<RoomLevelMark> {
        var levels = Set<RoomLevelMark>()
        for kind in roomKinds {
            switch kind {
            case .timeline: levels.insert(.timeline)
            case .receipts: levels.insert(.receipts)
            case .membership: levels.insert(.membership)
            case .accountData: levels.insert(.accountData)
            case .pushRules: levels.insert(.coarse)
            case .decryption, .redactions, .relations:
                if events[kind]?.isEmpty ?? true {
                    levels.insert(.coarse)
                }
            default:
                break
            }
        }
        return levels
    }
}

/// An input marked at a room scope, as counting treats it.
enum RoomLevelMark: Sendable, Hashable {
    /// The timeline changed (placements, gaps).
    case timeline
    /// Own receipts or the read marker changed.
    case receipts
    /// Membership changed.
    case membership
    /// Room account data changed (`m.marked_unread`).
    case accountData
    /// A whole-room change that names no event (decryption, redactions or relations), or a change of whose events
    /// count (a sender ignored or no longer ignored, marked as `pushRules` at the room): the room is rebuilt.
    case coarse
}

/// The room's `m.marked_unread` flag from room account data (U13).
enum MarkedUnreadFlag {
    /// The flag of `room`: `yes` only when the document decodes and says `unread: true`.
    static func read<Store: UnreadReading & ~Copyable>(room: RoomNid, in store: borrowing Store) throws(StoreFailure) -> MarkedUnread {
        guard let bytes = try store.query(AccountDataQuery.ofKey, Parameters(AccountDataScopeKind.room, room.value, AccountDataTypes.markedUnread)).first,
            let root = try? JSONDocument.parse(bytes).root, let content = try? MarkedUnreadContent(json: root)
        else {
            return .no
        }
        return content.unread ? .yes : .no
    }

    /// The message `room` is unread from (Mark Unread from Here): set only while the flag is, from the same document.
    static func boundary<Store: UnreadReading & ~Copyable>(room: RoomNid, in store: borrowing Store) throws(StoreFailure) -> EventId? {
        guard let bytes = try store.query(AccountDataQuery.ofKey, Parameters(AccountDataScopeKind.room, room.value, AccountDataTypes.markedUnread)).first,
            let root = try? JSONDocument.parse(bytes).root, let content = try? MarkedUnreadContent(json: root)
        else {
            return nil
        }
        return content.unreadFrom
    }
}

/// The bytes of the room's `m.marked_unread` document as Fabric writes it.
enum MarkedUnreadDocument {
    /// `{"unread":…}`, with the message the room is unread from when the flag is set from one.
    static func content(_ flag: MarkedUnread, from: EventId?) -> [UInt8] {
        var extensions = JSONObject()
        if flag == .yes, let from {
            extensions = JSONObject(members: [JSONObject.Member(key: MarkedUnreadContent.unreadFromKey, value: .string(from.rawValue))])
        }
        return MarkedUnreadContent(unread: flag == .yes, extensions: extensions).jsonValue().encoded()
    }
}

/// Account-data type names counts read and write.
enum AccountDataTypes {
    /// `m.marked_unread`.
    static let markedUnread = "m.marked_unread"
    /// `m.fully_read`.
    static let fullyRead = "m.fully_read"
}

/// Keeps the account-wide counting facts of the transaction being built, so the per-room runs of one batch
/// (DC 4.1 runs projections inside each room's savepoint) parse push rules once instead of once per room.
///
/// An entry is valid for one generation, one pending commit and one set of account-scope marks: a commit
/// moves the pending commit on, and a transaction that writes push rules or global account data changes the
/// marks, so a stale entry is never read. A transaction that rolls back leaves an entry for facts it read
/// before any write of its own, which is still what the store holds.
final class CountingFactsCache: Sendable {
    /// The entry.
    private let entry = Mutex<CachedFacts?>(nil)
    private let decoder = StoredPushRules()

    /// An empty cache.
    init() {}

    /// The facts for the transaction building `commit`, read once.
    func facts(account: UserId, commit: CommitSeq, in txn: borrowing WriteTransaction) throws(StoreFailure) -> AccountCountingFacts {
        let key = CachedFactsKey(
            generation: txn.generation, commit: commit,
            marks: txn.dirty.scopes(of: .pushRules).union(txn.dirty.scopes(of: .accountData).filter { $0 == .account }))
        if let cached = entry.withLock({ $0 }), cached.key == key {
            return cached.facts
        }
        let facts = try AccountCountingFacts.read(account: account, in: txn, decoder: decoder)
        entry.withLock { $0 = CachedFacts(key: key, facts: facts) }
        return facts
    }
}

/// One cached entry.
private struct CachedFacts: Sendable {
    /// What it is valid for.
    let key: CachedFactsKey
    /// The facts.
    let facts: AccountCountingFacts
}

/// The transaction an entry is valid for.
private struct CachedFactsKey: Sendable, Equatable {
    /// The writer's generation.
    let generation: OwnershipGeneration
    /// The commit being built.
    let commit: CommitSeq
    /// Account-scope marks of push rules and account data so far.
    let marks: Set<DirtyScope>
}
