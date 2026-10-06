internal import FabricAPI
internal import FabricCore
internal import FabricStore
internal import os

/// After the skeleton of a continuity loss, rooms the store holds as joined that the skeleton did not name are
/// reconciled to `left` once `GET /joined_rooms` confirms the server no longer lists them (DC 6.8, rooms report M3):
/// the skeleton alone proves nothing, since a server may omit a room, so the room list stays visible until the
/// server says otherwise.
///
/// The step is best effort: a failed read leaves the rooms joined, and the next continuity loss or the rooms' own
/// next deltas settle them.
struct JoinedRoomsReconciliation {
    /// The engine's dependencies.
    let parts: SyncEngineParts

    /// Reconciles the joined rooms absent from a skeleton that named `present`.
    func reconcile(present: Set<RoomId>) async {
        let stored: [RoomId]
        do {
            stored = try await parts.readers.read { snapshot throws(StoreFailure) in
                try snapshot.query(JoinedRoomsQuery.all, NoBindings()).compactMap { try? RoomId($0) }
            }.value
        } catch {
            Log.sync.error("joined-room reconciliation could not read the store: \(error.caseName, privacy: .public)")
            return
        }
        let absent = Set(stored).subtracting(present)
        guard !absent.isEmpty else {
            return
        }
        let listed: Set<RoomId>
        do {
            let received = try await parts.sender.read(
                GetJoinedRooms(), scope: .account(parts.store.account), options: ReadOptions(base: SendOptions(priority: .maintenance, trace: .random())))
            listed = Set(received.value.joinedRooms)
        } catch {
            Log.sync.error("joined-room reconciliation could not read /joined_rooms: \(error.failureClass?.name.rawValue ?? "cancelled", privacy: .public)")
            return
        }
        let left = absent.subtracting(listed)
        guard !left.isEmpty else {
            return
        }
        let ingest = RoomStateIngest(account: parts.user)
        do {
            _ = try await parts.writer.write(
                .job(JobName("sync.joinedRoomsReconciliation"), .random()), context: parts.contexts.context(receivedAt: ContinuousClock.now)
            ) { txn throws(StoreFailure) in
                for room in left {
                    _ = try ingest.applyOwnMembership(.left, room: room, in: &txn)
                }
            }
            Log.sync.notice("joined-room reconciliation: \(left.count, privacy: .public) rooms the server no longer lists are left")
        } catch {
            Log.sync.error("joined-room reconciliation could not commit: \(error.caseName, privacy: .public)")
        }
    }
}

/// The rooms the store holds as joined.
private enum JoinedRoomsQuery: StoreQuery {
    /// Every joined room.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// A room ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT r.room_id FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE m.own_membership = 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
