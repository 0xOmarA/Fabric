package import FabricCore
package import FabricE2EE
package import FabricNotify
package import FabricStore
package import FabricSync
internal import FabricVoIP
internal import os

/// What a notification response needs from the account store to become a command (PN 1.8.7): destinations carry
/// store nids only (PN 1.7.10), commands carry Matrix identifiers, so the router resolves them through a reader,
/// which any process may open (backbone 3.4).
package protocol DestinationResolving: Sendable {
    /// The room of `nid` in `account`'s store.
    func room(_ nid: RoomNid, of account: AccountKey) async -> Resolved<RoomId>
    /// The room of a pending invitation that the account can see.
    func invitedRoom(_ nid: RoomNid, epoch: Int64, of account: AccountKey) async -> Resolved<RoomId>
    /// The event of `nid` in `account`'s store.
    func event(_ nid: EventNid, of account: AccountKey) async -> Resolved<EventId>
    /// The message and its room, resolved within the store that posted the notification.
    func notifiedMessage(room: RoomNid, event: EventNid, thread: EventNid?, storeTag: StoreTag, of account: AccountKey)
        async -> Resolved<NotifiedMessage>
    /// The receipt kind the user chose (`notify_prefs.receipt_visibility`), read at the moment of reading; nil when the
    /// store did not answer (`ReceiptKindRule` counts that as private).
    func receiptKind(of account: AccountKey) async -> OwnReceiptKind?
    /// The call a ring's invite started.
    func call(invite nid: EventNid, of account: AccountKey) async -> Resolved<RingingCall>
    /// The verification flow of an alert digest.
    func verificationFlow(_ digest: AlertKeyDigest, of account: AccountKey) async -> Resolved<FlowID>
}

extension DestinationResolving {
    /// A lookup that cannot verify invitation membership cannot act on the notification.
    package func invitedRoom(_ nid: RoomNid, epoch: Int64, of account: AccountKey) async -> Resolved<RoomId> { .unresolvable }

    /// A lookup that cannot check the store tag cannot resolve a message notification.
    package func notifiedMessage(room: RoomNid, event: EventNid, thread: EventNid?, storeTag: StoreTag, of account: AccountKey)
        async -> Resolved<NotifiedMessage>
    {
        .unresolvable
    }
}

/// Where the click of a message notification can land.
package enum NotifiedMessage: Sendable, Equatable {
    /// The message and the thread to open, when known.
    case message(RoomId, EventId, thread: EventId?)
    /// Only the room remains available.
    case unavailable(RoomId)
}

/// A resolution.
package enum Resolved<Value: Sendable & Equatable>: Sendable, Equatable {
    /// Found.
    case found(Value)
    /// The store cannot answer (unreadable, not interned, gone): the response opens the UI instead.
    case unresolvable
}

/// The call a decline answers.
package struct RingingCall: Sendable, Equatable {
    /// The call's ID.
    package let call: CallID
    /// Whether the invite was version 0 (declined with a hangup) or later (declined with `m.call.reject`).
    package let level: CallLevel
}

/// The protocol level of a call (`call.level`).
package enum CallLevel: Sendable, Equatable {
    /// Version 0: no reject; a decline is a hangup.
    case legacy
    /// Version 1 or later.
    case current
}

/// Where the resolver finds each account's readers: the process's account runtimes or its observer readers.
package protocol AccountReaders: Sendable {
    /// `account`'s reader pool, unavailable when the store cannot be read now.
    func readers(for account: AccountKey) async -> ReaderLookup
}

/// An account's readers, or why there are none.
package enum ReaderLookup: Sendable {
    /// The pool.
    case readers(ReaderPool)
    /// The store cannot be read now (no store, sealing key unavailable).
    case unavailable
}

/// The resolver over the account stores' readers.
package struct StoreDestinationResolver: DestinationResolving {
    /// The readers.
    private let readers: any AccountReaders

    /// A resolver over `readers`.
    package init(readers: any AccountReaders) {
        self.readers = readers
    }

    /// The room of `nid`.
    package func room(_ nid: RoomNid, of account: AccountKey) async -> Resolved<RoomId> {
        await read(account) { snapshot throws(StoreFailure) in
            guard case .interned(let room) = try snapshot.identifier(of: nid) else {
                return .unresolvable
            }
            return .found(room)
        }
    }

    /// Confirms that the notification still names a visible invitation before submitting a membership action.
    package func invitedRoom(_ nid: RoomNid, epoch: Int64, of account: AccountKey) async -> Resolved<RoomId> {
        await read(account) { snapshot throws(StoreFailure) in
            guard case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot), meta.membershipEpoch.value == epoch,
                try ShownInvitations.contains(nid, in: snapshot), case .interned(let room) = try snapshot.identifier(of: nid) else {
                return .unresolvable
            }
            return .found(room)
        }
    }

    /// The event of `nid`.
    package func event(_ nid: EventNid, of account: AccountKey) async -> Resolved<EventId> {
        await read(account) { snapshot throws(StoreFailure) in
            guard case .interned(let event) = try snapshot.identifier(of: nid) else {
                return .unresolvable
            }
            return .found(event)
        }
    }

    /// Resolves both references in one snapshot, rejecting stale store identities and foreign room references.
    package func notifiedMessage(room: RoomNid, event: EventNid, thread: EventNid?, storeTag: StoreTag, of account: AccountKey)
        async -> Resolved<NotifiedMessage>
    {
        await read(account) { snapshot throws(StoreFailure) in
            let meta = try snapshot.storeMeta()
            guard StoreTag(storeID: meta.storeID.bytes) == storeTag,
                  case .interned(let roomID) = try snapshot.identifier(of: room) else { return .unresolvable }
            guard case .interned(let eventID) = try snapshot.identifier(of: event),
                  case .interned(let reference) = try snapshot.lookup(eventID), reference.container == room else {
                return .found(.unavailable(roomID))
            }
            switch try RelationsRead.threadAssignment(of: eventID, in: snapshot) {
            case .thread(let root):
                return .found(.message(roomID, eventID, thread: root))
            case .main:
                return .found(.message(roomID, eventID, thread: nil))
            case .notComputed, .unresolved:
                if let thread, case .interned(let root) = try snapshot.identifier(of: thread),
                   case .interned(let reference) = try snapshot.lookup(root), reference.container == room {
                    return .found(.message(roomID, eventID, thread: root))
                }
                return .found(.message(roomID, eventID, thread: nil))
            }
        }
    }

    /// The receipt kind; nil when the preference cannot be read, never a guess (`ReceiptKindRule`).
    package func receiptKind(of account: AccountKey) async -> OwnReceiptKind? {
        let resolved: Resolved<ReceiptChoice> = await read(account) { snapshot throws(StoreFailure) in
            switch try LedgerPreferences.read(in: snapshot).receipts {
            case .publicReceipt: .found(.publicReceipt)
            case .privateReceipt: .found(.privateReceipt)
            }
        }
        switch resolved {
        case .found(.privateReceipt): return .readPrivate
        case .found(.publicReceipt): return .read
        case .unresolvable: return nil
        }
    }

    /// The call of a ring's invite.
    package func call(invite nid: EventNid, of account: AccountKey) async -> Resolved<RingingCall> {
        await read(account) { snapshot throws(StoreFailure) in
            guard let row = try snapshot.query(RingingCallQuery.byInvite, nid.value).first, let call = try? CallID(row.call) else {
                return .unresolvable
            }
            return .found(RingingCall(call: call, level: row.level == 1 ? .legacy : .current))
        }
    }

    /// The flow of a verification alert: the shown alert whose key digest is `digest`.
    package func verificationFlow(_ digest: AlertKeyDigest, of account: AccountKey) async -> Resolved<FlowID> {
        await read(account) { snapshot throws(StoreFailure) in
            for key in try snapshot.query(VerificationAlertKeysQuery.all, NoBindings()) {
                guard key.count > 2, key[0] == UInt8(ascii: "v"), key[1] == UInt8(ascii: ":") else {
                    continue
                }
                let flow = String(decoding: key.dropFirst(2), as: UTF8.self)
                if AlertKeyDigest(of: .verificationFlow(flow)) == digest, let id = try? FlowID(flow) {
                    return .found(id)
                }
            }
            return .unresolvable
        }
    }

    /// Runs `body` on `account`'s snapshot; an unreadable store resolves nothing.
    private func read<Value: Sendable & Equatable>(
        _ account: AccountKey, _ body: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Resolved<Value>
    ) async -> Resolved<Value> {
        guard case .readers(let pool) = await readers.readers(for: account) else {
            return .unresolvable
        }
        do {
            return try await pool.read(body).value
        } catch {
            Log.notifications.error("a notification response could not be resolved: \(cases: error)")
            return .unresolvable
        }
    }
}

/// The receipt visibility as resolved.
private enum ReceiptChoice: Sendable, Equatable {
    /// `m.read`.
    case publicReceipt
    /// `m.read.private`.
    case privateReceipt
}

/// A call row's ID and level.
struct RingingCallRow: Sendable, SQLRowDecodable {
    /// The call ID text.
    let call: String
    /// The level code (1 legacy, 2 current).
    let level: Int64

    /// Decodes `call_id, level`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        call = try row.text(0)
        level = try row.int64(1)
    }
}

/// The call an invite event started (ES's `call` table, read by nid).
enum RingingCallQuery: StoreQuery {
    /// By invite.
    case byInvite

    /// The invite's event nid.
    typealias Bindings = Int64
    /// The call.
    typealias Row = RingingCallRow

    /// The SQL.
    var sql: StaticString { "SELECT call_id, level FROM call WHERE invite_event_nid = ?" }
    /// `voip`.
    var module: SchemaModuleID { .voip }
}

/// The keys of the verification alerts the ledger holds.
enum VerificationAlertKeysQuery: StoreQuery {
    /// Every one.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The key bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT alert_key FROM notify_alert WHERE kind = 1" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
