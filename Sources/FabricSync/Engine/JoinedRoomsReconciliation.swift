internal import FabricAPI
internal import FabricCore
internal import FabricJSON
internal import FabricStore
internal import os

/// After the skeleton of a continuity loss, rooms the store holds as joined that the skeleton did not name are
/// reconciled to `left` once `GET /joined_rooms` confirms the server no longer lists them (DC 6.8, rooms report M3):
/// the skeleton alone proves nothing, since a server may omit a room, so the room list stays visible until the
/// server says otherwise.
///
/// The step is best effort: a failed read leaves the rooms joined, and the next continuity loss or the rooms' own
/// next deltas settle them.
///
/// A guest may not call `/joined_rooms` (DC 9.10, `guest_access.md`): its owner reads each absent room's own member
/// state instead (`GET /rooms/{roomId}/state/m.room.member/{userId}`, listed). The room is left when that event's
/// membership is not `join`, or when the server answers 403 or 404 (the guest is not in the room); a transient failure
/// leaves it joined, as a failed `/joined_rooms` read does for a member.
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
        let left: Set<RoomId>
        switch parts.absentRooms {
        case .joinedRoomsList:
            let listed: Set<RoomId>
            do {
                let received = try await parts.sender.read(
                    GetJoinedRooms(), scope: .account(parts.store.account), options: ReadOptions(base: SendOptions(priority: .maintenance, trace: .random())))
                listed = Set(received.value.joinedRooms)
            } catch {
                let failure = error.failureClass?.name.rawValue ?? "cancelled"
                Log.sync.error("joined-room reconciliation could not read /joined_rooms: \(failure, privacy: .public)")
                return
            }
            left = absent.subtracting(listed)
        case .ownMemberState:
            left = await roomsLeftByOwnMemberState(absent)
        }
        guard !left.isEmpty else {
            return
        }
        let ingest = RoomStateIngest(account: parts.user)
        do {
            _ = try await parts.writer.write(
                .job(JobName("sync.joinedRoomsReconciliation"), .random()), context: parts.currentContext()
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

extension JoinedRoomsReconciliation {
    /// The absent rooms whose own member state shows the account is no longer joined: one listed state read per room.
    private func roomsLeftByOwnMemberState(_ absent: Set<RoomId>) async -> Set<RoomId> {
        guard let member = try? EventType("m.room.member") else {
            return []
        }
        var left: Set<RoomId> = []
        for room in absent.sorted(by: { $0.rawValue < $1.rawValue }) {
            let read = GetRoomStateWithKey(roomId: room, eventType: member, stateKey: StateKey(parts.user.rawValue))
            do {
                let received = try await parts.sender.read(
                    read, scope: .account(parts.store.account), options: ReadOptions(base: SendOptions(priority: .maintenance, trace: .random())))
                if !Self.isJoin(received.value) {
                    left.insert(room)
                }
            } catch {
                switch error {
                case .rejected(_, status: 403), .rejected(_, status: 404):
                    left.insert(room)
                case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired, .rejected,
                    .protocolViolation, .cancelled, .localFault:
                    Log.sync.notice("an absent room's own member state could not be read; the room stays joined")
                }
            }
        }
        return left
    }
}

extension JoinedRoomsReconciliation {
    /// Whether a member event's content says `join`.
    private static func isJoin(_ content: JSONValue) -> Bool {
        guard case .object(let object) = content, case .string(let membership) = object["membership"] else {
            return false
        }
        return membership == "join"
    }
}

/// How rooms absent from a continuity loss's skeleton are settled (DC 6.8, 9.10).
package enum AbsentRoomReconciliation: Sendable, Equatable {
    /// `GET /joined_rooms` confirms which are gone: a full account.
    case joinedRoomsList
    /// Each room's own member state is read: a guest, whose list does not include `/joined_rooms`.
    case ownMemberState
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
