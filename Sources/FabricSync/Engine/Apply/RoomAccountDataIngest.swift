package import FabricCore
package import FabricJSON
package import FabricProtocol
package import FabricStore
internal import FabricWork

/// Stores a room's account data as the server sent it (DC 6.4 step 5e, 11.1, 11.3): `m.fully_read` moves the
/// marker, every other type is stored as the room's document of that type. A stored `m.marked_unread` document is
/// the account's value, so it also settles a local clear of the flag (`MarkedUnreadStanding`), whichever order the
/// batch's receipts and account data were applied in.
///
/// While a `sync.publishMarker` intent of the room's flag is live, the server's `m.marked_unread` document is not
/// stored (DC 11.5): the local flag is the value that intent publishes (a command's echo or a reset), which is newer
/// than any document the server sends before the publication lands, such as the echo of an earlier publication. Stored
/// anyway, that older document would become what the intent's `prepare` reads, and the command's flag would never
/// reach the server.
///
/// The room ingest and the replay of a quarantined room's residue both store through it.
///
/// ```swift
/// try RoomAccountDataIngest.apply(delta.accountData, room: room, account: account, in: &txn)
/// ```
package enum RoomAccountDataIngest {
    /// Stores every valid event of `accountData`, in order; an invalid one is skipped.
    package static func apply(_ accountData: [Decoded<AccountDataEvent>], room: RoomId, account: UserId, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        for decoded in accountData {
            guard case .valid(let event, _) = decoded else {
                continue
            }
            try store(event, room: room, account: account, in: &txn)
        }
    }

    /// Stores one room account-data event.
    static func store(_ event: AccountDataEvent, room: RoomId, account: UserId, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        switch event.type.rawValue {
        case AccountDataTypes.fullyRead:
            guard let target = try? event.content.view.decode(EventId.self, at: "event_id") else {
                return
            }
            try ReceiptIngest(account: account).applyFullyRead(target, room: room, in: &txn)
        case AccountDataTypes.markedUnread:
            let publishing = PublishMarkerPayload(room: room, target: .markedUnread, request: .notFrozen).key
            guard try IntentRecords.liveHolder(of: publishing, in: txn) == nil else {
                return
            }
            let nid = try txn.intern(room)
            try storeDocument(event, nid: nid, room: room, in: &txn)
            try MarkedUnreadEcho.settle(nid, in: &txn)
        default:
            try storeDocument(event, nid: try txn.intern(room), room: room, in: &txn)
        }
    }

    /// Writes the document of the event's type, marking `accountData` at the room.
    private static func storeDocument(_ event: AccountDataEvent, nid: RoomNid, room: RoomId, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(
            AccountDataUpsert.roomDocument, Parameters(nid.value, event.type.rawValue, event.content.raw.bytes),
            effect: .changes([.accountData: [.room(room)]]))
    }
}
