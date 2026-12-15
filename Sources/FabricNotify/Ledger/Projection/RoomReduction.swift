internal import FabricCore
internal import FabricStore
internal import FabricSync

/// What covers a room's candidates after the room's whole delta (PN 1.7.4 step 5, 1.7.8): DC's one effective read
/// position per scope (own receipts from any device, Fabric's own receipt applied at command import, the newest own
/// event, the own join), the `m.fully_read` marker for the main timeline, and the own membership.
///
/// Counts ask the same `ReadPosition`, so a notification is withdrawn exactly when its room stops counting it
/// (attack R1-B12). Positions are read once per scope per transaction, only for scopes that hold candidates.
struct RoomReduction {
    /// The room.
    let room: RoomNid
    /// Its ID.
    let roomId: RoomId
    /// The account's user.
    let account: UserId
    /// The own membership after the delta.
    let membership: OwnMembership
    /// Read positions by scope, read on first use.
    private var positions: [TimelineScope: ReadPositionResult] = [:]
    /// The `m.fully_read` key, read on first use.
    private var fullyRead: FullyReadKey = .unread

    /// The reduction facts of `room`.
    init(room: RoomNid, roomId: RoomId, account: UserId, membership: OwnMembership) {
        self.room = room
        self.roomId = roomId
        self.account = account
        self.membership = membership
    }

    /// Intake has already resolved both boundaries for a normal main-timeline
    /// arrival. No later main alert can be covered in this transaction.
    var checkedMainThrough: [UInt8]? {
        guard membership == .joined, let position = positions[.main], case .read(let marker) = fullyRead else { return nil }
        let key = marker ?? OrderBytes.start
        if case .at(let at) = position, OrderBytes.precedes(key, at.key.bytes) { return at.key.bytes }
        return key
    }

    /// What covers a candidate of `thread` at `order`, if anything: a read position (the own-event term reads as
    /// "own later event"), or for the main timeline the read marker.
    mutating func coverage(order: [UInt8], thread: EventNid?, in txn: borrowing WriteTransaction) throws(StoreFailure) -> ReadCoverage? {
        let scope: TimelineScope = thread.map { .thread(root: $0) } ?? .main
        let position: ReadPositionResult
        if let known = positions[scope] {
            position = known
        } else {
            position = try ReadPosition.effective(room: room, scope: scope, account: account, in: txn)
            positions[scope] = position
        }
        if case .at(let at) = position, !OrderBytes.precedes(at.key.bytes, order) {
            switch at.term {
            case .ownEvent: return .ownLaterEvent
            case .receipt, .ownJoin, .markedUnread: return .receipt
            }
        }
        guard thread == nil else {
            return nil
        }
        if case .unread = fullyRead {
            fullyRead = .read(try txn.query(FullyReadKeyQuery.ofRoom, room).first?.key)
        }
        if case .read(let key?) = fullyRead, !OrderBytes.precedes(key, order) {
            return .readMarker
        }
        return nil
    }
}

/// What covers a candidate.
enum ReadCoverage: Sendable, Equatable {
    /// A read position set by a receipt or the own join.
    case receipt
    /// A read position set by the user's own later event.
    case ownLaterEvent
    /// The `m.fully_read` marker.
    case readMarker

    /// The withdrawal of a shown candidate it covers.
    var withdrawal: WithdrawalReason {
        switch self {
        case .receipt: .receipt
        case .ownLaterEvent: .ownLaterEvent
        case .readMarker: .readMarker
        }
    }
}

/// The marker key as read in this transaction.
private enum FullyReadKey {
    /// Not read yet.
    case unread
    /// Read: the resolved key, when the marker names a placed event.
    case read([UInt8]?)
}

/// A room's resolved `m.fully_read` key.
struct FullyReadKeyRow: Sendable, SQLRowDecodable {
    /// The key, when the marker's event is placed in main.
    let key: [UInt8]?

    /// Decodes `resolved_key`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try row.optionalBlob(0)
    }
}

/// Reads a room's read marker.
enum FullyReadKeyQuery: StoreQuery {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The row.
    typealias Row = FullyReadKeyRow

    /// The SQL.
    var sql: StaticString { "SELECT resolved_key FROM fully_read WHERE room_nid = ?1" }
    /// `notify`, reading DC's table.
    var module: SchemaModuleID { .notify }
    /// Runs per room with open candidates.
    var heat: StatementHeat { .hot }
}
