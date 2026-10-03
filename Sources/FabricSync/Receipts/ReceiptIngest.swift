package import FabricCore
package import FabricProtocol
package import FabricStore

/// Stores receipts and the own `m.fully_read` marker (DC 11.1): received ones from a room's sync delta and
/// the local echo of the user's own at command import (DC 11.5).
///
/// Each row keeps the event the latest receipt of its key names, placed or not, and the greatest main-sequence
/// key any receipt of the key named (`resolved_key`), which never decreases. A receipt for an event that is in
/// a gap, an island or a quarantined delta is stored unresolved and takes effect in the transaction that
/// places its event (`ReceiptResolution`), before the ledger evaluates that event (attack R3-INTEGRITY-03).
///
/// Marks: the user's own `m.read` and `m.read.private` receipts mark `receipts` at the room (and at the
/// thread for a threaded receipt) only when the row changed; every other receipt marks `othersReceipts`, which
/// no projection reads, so other users' receipt traffic recounts nothing (attack R1-P5). An own unthreaded
/// receipt that moves clears the room's `m.marked_unread` flag locally (U13).
///
/// ```swift
/// try ReceiptIngest(account: account).apply(delta.receipts.compactMap(\.value), room: delta.room, in: &txn)
/// ```
package struct ReceiptIngest: Sendable {
    /// The account whose receipts are its own.
    package let account: UserId

    /// An ingest for `account`.
    package init(account: UserId) {
        self.account = account
    }

    /// Stores the receipts of one room, already coalesced to the latest per (user, type, thread) (Law 21).
    package func apply(_ entries: [ReceiptEntry], room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard !entries.isEmpty else {
            return
        }
        let roomNid = try txn.intern(room)
        let place = try ReceiptPlacement(room: roomNid, in: txn)
        let own = try txn.intern(account)
        for entry in entries {
            let user = try txn.intern(entry.user)
            let scope: ReceiptScope =
                switch entry.thread {
                case .unthreaded: .unthreaded
                case .main: .main
                case .thread(let root): .thread(root: try txn.intern(root, receivedIn: roomNid).nid)
                }
            let threadRoot: EventId? =
                switch entry.thread {
                case .unthreaded, .main: nil
                case .thread(let root): root
                }
            let timestamp: Int64? =
                switch entry.timestamp {
                case .present(let instant): instant.milliseconds
                case .absent, .invalid: nil
                }
            let receipt = StoredReceipt(
                room: room, roomNid: roomNid, user: user, kind: StoredReceiptKind(entry.type), scope: scope, threadRoot: threadRoot,
                event: try txn.intern(entry.event, receivedIn: roomNid).nid, timestamp: timestamp)
            try store(receipt, isOwn: user == own ? .own : .other, place: place, in: &txn)
        }
    }

    /// Stores the user's `m.fully_read` marker from room account data.
    package func applyFullyRead(_ event: EventId, room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let roomNid = try txn.intern(room)
        let nid = try txn.intern(event, receivedIn: roomNid).nid
        try storeFullyRead(nid, room: room, roomNid: roomNid, place: try ReceiptPlacement(room: roomNid, in: txn), in: &txn)
    }

    /// Applies the local echo of the user's own receipt at command import, so counts drop in the import
    /// transaction (DC 11.5).
    func echoOwnReceipt(_ kind: OwnReceiptKind, scope: ReceiptScope, event: EventNid, room: RoomId, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let roomNid = try txn.intern(room)
        let threadRoot: EventId? =
            switch scope {
            case .unthreaded, .main: nil
            case .thread(let root):
                switch try txn.identifier(of: root) {
                case .interned(let id): id
                case .notInterned: nil
                }
            }
        let receipt = StoredReceipt(
            room: room, roomNid: roomNid, user: try txn.intern(account), kind: kind.stored, scope: scope, threadRoot: threadRoot,
            event: event, timestamp: nil)
        try store(receipt, isOwn: .own, place: try ReceiptPlacement(room: roomNid, in: txn), in: &txn)
    }

    /// Applies the local echo of the user's own `m.fully_read` marker at command import.
    func echoFullyRead(_ event: EventNid, room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let roomNid = try txn.intern(room)
        try storeFullyRead(event, room: room, roomNid: roomNid, place: try ReceiptPlacement(room: roomNid, in: txn), in: &txn)
    }

    /// Writes one receipt row with its marks.
    private func store(_ receipt: StoredReceipt, isOwn: ReceiptOwner, place: ReceiptPlacement, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let offered = try place.key(of: receipt.event, in: txn)
        let bindings = Parameters(
            receipt.roomNid, receipt.user, receipt.kind.code, receipt.kind.raw, receipt.scope.code, receipt.scope.rootValue,
            receipt.event, receipt.timestamp, offered?.bytes)
        switch (isOwn, receipt.kind.movesReadPosition) {
        case (.own, .movesPosition):
            let before = try txn.query(
                ReceiptRowQuery.byKey,
                Parameters(receipt.roomNid, receipt.user, receipt.kind.raw, receipt.scope.code, receipt.scope.rootValue)
            ).first
            let resolved = [before?.resolved, offered].compactMap { $0 }.max()
            guard before?.event != receipt.event || before?.resolved != resolved else {
                return
            }
            try txn.execute(ReceiptUpsert.receipt, bindings, effect: .changes([.receipts: receipt.ownScopes]))
            if receipt.scope == .unthreaded, before?.event != receipt.event {
                try MarkedUnreadEcho.clear(room: receipt.room, nid: receipt.roomNid, in: &txn)
            }
        case (.own, .positionNeutral), (.other, _):
            try txn.execute(ReceiptUpsert.receipt, bindings, effect: .changes([.othersReceipts: [.room(receipt.room)]]))
        }
    }

    /// Writes the fully-read marker with its mark when it changed.
    private func storeFullyRead(_ event: EventNid, room: RoomId, roomNid: RoomNid, place: ReceiptPlacement, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let offered = try place.key(of: event, in: txn)
        let before = try txn.query(FullyReadQuery.ofRoom, roomNid).first
        let resolved = [before?.resolved, offered].compactMap { $0 }.max()
        guard before?.event != event || before?.resolved != resolved else {
            return
        }
        try txn.execute(
            FullyReadUpsert.marker, Parameters(roomNid, event, offered?.bytes), effect: .changes([.receipts: [.room(room)]]))
    }
}

/// Where a room's events are placed, for receipt resolution.
struct ReceiptPlacement {
    /// The room's main sequence, when one exists.
    let main: SequenceID?

    /// The placement facts of `room`.
    init(room: RoomNid, in txn: borrowing WriteTransaction) throws(StoreFailure) {
        main = try txn.query(MainSequenceQuery.ofRoom, room).first?.sequence
    }

    /// The main-sequence key of `event`, when it is placed in main.
    func key(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> OrderKey? {
        guard let main, let slot = try txn.query(UnreadEventSlotQuery.ofEvent, event).first, slot.sequence == main else {
            return nil
        }
        return slot.key
    }
}

/// One receipt about to be stored.
private struct StoredReceipt {
    /// The room.
    let room: RoomId
    /// Its integer.
    let roomNid: RoomNid
    /// The receipt's user.
    let user: UserNid
    /// Its type.
    let kind: StoredReceiptKind
    /// Its thread.
    let scope: ReceiptScope
    /// The thread root's ID, for a threaded receipt whose root is known.
    let threadRoot: EventId?
    /// The event it names.
    let event: EventNid
    /// `ts`, when sent.
    let timestamp: Int64?

    /// The scopes an own read receipt marks: the room, and the thread for a threaded one (DC 4.3).
    var ownScopes: Set<DirtyScope> {
        guard let threadRoot else {
            return [.room(room)]
        }
        return [.room(room), .thread(room, root: threadRoot)]
    }
}

/// Whose receipt a row is.
private enum ReceiptOwner {
    /// The account's own.
    case own
    /// Another user's.
    case other
}

/// A receipt type as stored: the code and the raw type text (DC 3.4 keeps unknown types verbatim).
struct StoredReceiptKind: Sendable, Equatable {
    /// The code.
    let code: FabricStore.ReceiptType
    /// The raw type.
    let raw: String

    /// `m.read`.
    static let read = StoredReceiptKind(code: .read, raw: "m.read")
    /// `m.read.private`.
    static let readPrivate = StoredReceiptKind(code: .readPrivate, raw: "m.read.private")

    /// A kind from its parts.
    init(code: FabricStore.ReceiptType, raw: String) {
        self.code = code
        self.raw = raw
    }

    /// The stored form of a received type; `m.fully_read` inside `m.receipt` is not the marker and is kept as
    /// an unknown type.
    init(_ type: FabricProtocol.ReceiptType) {
        switch type {
        case .read: self = .read
        case .readPrivate: self = .readPrivate
        case .fullyRead, .unknown: self.init(code: .unknown, raw: type.wireValue)
        }
    }

    /// The kind of a stored raw type.
    init(raw: String) {
        switch raw {
        case Self.read.raw: self = .read
        case Self.readPrivate.raw: self = .readPrivate
        default: self.init(code: .unknown, raw: raw)
        }
    }

    /// Whether a receipt of this type is a term of the read position (DC 11.3).
    var movesReadPosition: ReadPositionEffect {
        switch code {
        case .read, .readPrivate: .movesPosition
        case .unknown: .positionNeutral
        }
    }
}

/// Whether a receipt type moves the read position.
enum ReadPositionEffect: Sendable, Equatable {
    /// `m.read` and `m.read.private`.
    case movesPosition
    /// Any other type.
    case positionNeutral
}

/// The two own receipt types Fabric sends (DC 11.5 `kind: .read | .readPrivate`).
package enum OwnReceiptKind: Sendable, Hashable {
    /// `m.read`: visible to others.
    case read
    /// `m.read.private`: clears counts without advertising (spec private receipts).
    case readPrivate

    /// The stored kind.
    var stored: StoredReceiptKind {
        switch self {
        case .read: .read
        case .readPrivate: .readPrivate
        }
    }
}
