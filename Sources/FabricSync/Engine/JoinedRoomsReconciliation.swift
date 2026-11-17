internal import FabricAPI
internal import FabricCore
internal import FabricJSON
internal import FabricStore
internal import FabricWork
internal import os

/// After the skeleton of a continuity loss, rooms the store holds as joined that the skeleton did not name are
/// reconciled to `left` once `GET /joined_rooms` confirms the server no longer lists them (DC 6.8, rooms report M3):
/// the skeleton alone proves nothing, since a server may omit a room, so the room list stays visible until the
/// server says otherwise.
///
/// A read that fails (a 429, a 502, an answer lost in the burst after the full sync) leaves the rooms joined for now
/// and queues, in the same commit, the targeted read of each absent room's own membership
/// (`VerifyOwnMembershipKind`, `mustSucceed`): the intent engine asks again at the growing pace (2 s doubling to 300 s,
/// sooner at a recovery) until the server answers, and a 403, a 404 or a membership other than `join` leaves the room.
/// Before 2026-11-16 a failed read was asked once and forgotten, and a room left on another device stayed in the sidebar
/// for good, since a room the user left sends them no update that would settle it.
///
/// A guest may not call `/joined_rooms` (DC 9.10, `guest_access.md`): its owner reads each absent room's own member
/// state instead (`GET /rooms/{roomId}/state/m.room.member/{userId}`, listed). The room is left when that event's
/// membership is not `join`, or when the server answers 403 or 404 (the guest is not in the room); a transient failure
/// queues the same intent for the room, as a failed `/joined_rooms` read does for a member.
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
        let settlement: AbsentSettlement
        switch parts.absentRooms {
        case .joinedRoomsList:
            do {
                let received = try await parts.sender.read(
                    GetJoinedRooms(), scope: .account(parts.store.account), options: ReadOptions(base: SendOptions(priority: .maintenance, trace: .random())))
                settlement = AbsentSettlement(left: absent.subtracting(received.value.joinedRooms), unsettled: [])
            } catch {
                let failure = error.failureClass?.name.rawValue ?? "cancelled"
                Log.sync.error("joined-room reconciliation could not read /joined_rooms: \(failure, privacy: .public); each absent room is checked again")
                settlement = AbsentSettlement(left: [], unsettled: absent)
            }
        case .ownMemberState:
            settlement = await settleByOwnMemberState(absent)
        }
        guard !settlement.left.isEmpty || !settlement.unsettled.isEmpty else {
            return
        }
        let ingest = RoomStateIngest(account: parts.user)
        let creator = IntentCreator(kinds: parts.kinds)
        do {
            _ = try await parts.writer.write(
                .job(JobName("sync.joinedRoomsReconciliation"), .random()), context: parts.currentContext()
            ) { txn throws(StoreFailure) in
                for room in settlement.left {
                    _ = try ingest.applyOwnMembership(.left, room: room, in: &txn)
                }
                for room in settlement.unsettled.sorted(by: { $0.rawValue < $1.rawValue }) {
                    try VerifyOwnMembershipKind.enqueue(room, stored: .joined, creator: creator, trace: .random(), in: &txn)
                }
            }
            Log.sync.notice(
                "joined-room reconciliation: \(settlement.left.count, privacy: .public) rooms left, \(settlement.unsettled.count, privacy: .public) checked again")
        } catch {
            Log.sync.error("joined-room reconciliation could not commit: \(error.caseName, privacy: .public)")
        }
    }
}

extension JoinedRoomsReconciliation {
    /// The absent rooms whose own member state shows the account is no longer joined, and those whose read failed for
    /// now: one listed state read per room.
    private func settleByOwnMemberState(_ absent: Set<RoomId>) async -> AbsentSettlement {
        guard let member = try? EventType("m.room.member") else {
            return AbsentSettlement(left: [], unsettled: absent)
        }
        var left: Set<RoomId> = []
        var unsettled: Set<RoomId> = []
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
                    Log.sync.notice("an absent room's own member state could not be read; the room is checked again")
                    unsettled.insert(room)
                }
            }
        }
        return AbsentSettlement(left: left, unsettled: unsettled)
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

/// What the reconciliation learned of the absent rooms.
private struct AbsentSettlement {
    /// The rooms the server no longer has the account in.
    let left: Set<RoomId>
    /// The rooms whose answer failed for now: their own membership is checked again (`VerifyOwnMembershipKind`).
    let unsettled: Set<RoomId>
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
