internal import FabricCore
internal import FabricStore

/// What `sync.publishMarker` reads and writes in the store (DC 11.5): the newest desired value of its marker
/// when it prepares, and the acknowledged position when it records.
enum MarkerDesire {
    /// The value the intent should publish now.
    static func read(_ payload: PublishMarkerPayload, account: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> DesiredMarker
    {
        guard case .interned(let room) = try txn.lookup(payload.room) else {
            return .nothing
        }
        switch payload.target {
        case .markedUnread:
            switch try MarkedUnreadFlag.read(room: room, in: txn) {
            case .yes: return .desired(try MarkedUnreadFlag.boundary(room: room, in: txn).map(FrozenMarker.unreadFrom) ?? .flag(.unread))
            case .no: return .desired(.flag(.read))
            }
        case .receipt, .fullyRead:
            guard let key = try outboxKey(payload, room: room, in: txn), let row = try ReceiptOutbox.row(key, in: txn),
                case .interned(let event) = try txn.identifier(of: row.event)
            else {
                return .nothing
            }
            return .desired(.event(event))
        }
    }

    /// Records that `frozen` was acknowledged, and whether a newer value is desired since.
    static func acknowledge(_ frozen: FrozenMarker, payload: PublishMarkerPayload, account: UserId, in txn: inout WriteTransaction)
        throws(StoreFailure) -> OutboxProgress
    {
        guard case .interned(let room) = try txn.lookup(payload.room) else {
            return .upToDate
        }
        switch (payload.target, frozen) {
        case (.markedUnread, .flag), (.markedUnread, .unreadFrom):
            return try read(payload, account: account, in: txn) == .desired(frozen) ? .upToDate : .newerDesired
        case (.receipt, .event(let event)), (.fullyRead, .event(let event)):
            guard let key = try outboxKey(payload, room: room, in: txn), case .interned(let reference) = try txn.lookup(event) else {
                return .upToDate
            }
            if let sent = try ReceiptPlacement(room: room, in: txn).key(of: reference.nid, in: txn) {
                try ReceiptOutbox.acknowledge(key, sent: sent, in: &txn)
            }
            return try ReceiptOutbox.row(key, in: txn)?.pending ?? .upToDate
        case (.markedUnread, .event), (.receipt, .flag), (.fullyRead, .flag), (.receipt, .unreadFrom), (.fullyRead, .unreadFrom):
            return .upToDate
        }
    }

    /// The outbox row of a receipt or fully-read target; nil when its thread root is not interned.
    private static func outboxKey(_ payload: PublishMarkerPayload, room: RoomNid, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> OutboxKey?
    {
        switch payload.target {
        case .receipt(let kind, let thread):
            return try MarkerScopes.scope(of: thread, in: txn).map { OutboxKey(room: room, kind: kind.markerKind, scope: $0) }
        case .fullyRead:
            return OutboxKey(room: room, kind: .fullyRead, scope: .unthreaded)
        case .markedUnread:
            return nil
        }
    }
}

/// What a marker intent should publish.
enum DesiredMarker: Sendable, Equatable {
    /// Nothing is desired (the outbox has no row).
    case nothing
    /// This value.
    case desired(FrozenMarker)
}

/// Converting command threads to stored scopes.
enum MarkerScopes {
    /// The stored scope of a command's thread; nil when the thread root is not interned (no receipt can name a
    /// thread the store has never seen).
    static func scope(of thread: MarkerThread, in txn: borrowing WriteTransaction) throws(StoreFailure) -> ReceiptScope? {
        switch thread {
        case .unthreaded: return .unthreaded
        case .main: return .main
        case .thread(let root):
            guard case .interned(let reference) = try txn.lookup(root) else {
                return nil
            }
            return .thread(root: reference.nid)
        }
    }
}
