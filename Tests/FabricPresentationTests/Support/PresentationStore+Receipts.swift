import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricWork

/// Receipts, the fully-read marker and the ignore list written through DC's production ingest, as a sync response
/// delivers them.
extension PresentationStore {
    /// Stores `user`'s receipt of `type` (`m.read` unless given) at `event` in `room`, unthreaded or in `thread` (`main`
    /// or a root's ID), with `ts` `timestamp`.
    func receipt(
        _ room: RoomId, from user: UserId, at event: String, type: String = "m.read", thread: String? = nil, readAt timestamp: Int64 = 1_700_000_500_000
    ) async throws {
        let threadMember = thread.map { ",\"thread_id\":\"\($0)\"" } ?? ""
        let json = "{\"\(event)\":{\"\(type)\":{\"\(user.rawValue)\":{\"ts\":\(timestamp)\(threadMember)}}}}"
        let entries = ReceiptEntry.entries(of: try EventContentView(try JSONDocument.parse(Array(json.utf8)).root)).compactMap { decoded -> ReceiptEntry? in
            guard case .valid(let entry, _) = decoded else {
                return nil
            }
            return entry
        }
        try await write { txn throws(StoreFailure) in
            try ReceiptIngest(account: Self.me).apply(entries, room: room, in: &txn)
        }
    }

    /// Stores the account's `m.fully_read` marker of `room` at `event`, as another device set it.
    func fullyRead(_ room: RoomId, at event: String) async throws {
        let id = try EventId(event)
        try await write { txn throws(StoreFailure) in
            try ReceiptIngest(account: Self.me).applyFullyRead(id, room: room, in: &txn)
        }
    }

    /// Stores `m.ignored_user_list` ignoring `users`.
    func ignore(_ users: [UserId]) async throws {
        let listed = users.map { "\"\($0.rawValue)\":{}" }.joined(separator: ",")
        let event = Decoded<AccountDataEvent>.decode(
            from: try JSONDocument.parse(Array(#"{"type":"m.ignored_user_list","content":{"ignored_users":{\#(listed)}}}"#.utf8)).root)
        try await write { txn throws(StoreFailure) in
            try GlobalAccountData.write([event], creator: IntentCreator(kinds: IntentKindRegistry()), trace: TraceID.random(), in: &txn)
        }
    }
}
