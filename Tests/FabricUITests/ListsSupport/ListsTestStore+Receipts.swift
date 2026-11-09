import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync

/// Read receipts written through DC's production ingest, as a sync response's ephemeral section delivers them.
extension ListsStore {
    /// Stores `user`'s receipt of `type` (`m.read` unless given) at `event` in `room`, unthreaded or in `thread` (`main`
    /// or a root's ID), with `ts` `timestamp`.
    @concurrent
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
        _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            try ReceiptIngest(account: Self.me).apply(entries, room: room, in: &txn)
        }
    }
}
