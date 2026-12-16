import FabricCore
import FabricE2EE
import FabricNotify
import FabricStore

/// Sync batches in the alert sources' store: a live segment whose transaction places room messages and, as EI's
/// to-device consumer does inside the same batch transaction, writes verification flows.
extension AlertFixture {
    /// Creates `room` with the user joined (membership epoch 1) and complete members `members` plus the user, as
    /// `LedgerFixture.createRoom` writes it.
    func createRoom(_ room: RoomId, members: [UserId]) async throws {
        try await write { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            try txn.execute(TestRoomSQL.insertMeta, Parameters(nid, OwnMembership.joined.rawValue, Int64(1)), effect: .changes([.membership: [.room(room)]]))
            for user in [Self.me] + members {
                let userNid = try txn.intern(user)
                try txn.execute(TestRoomSQL.insertMember, Parameters(nid, userNid, user.rawValue), effect: .changes([.membership: [.room(room)]]))
            }
            try txn.execute(TestRoomSQL.setPresentCount, Parameters(nid, Int64(members.count + 1)), effect: .changes([.membership: [.room(room)]]))
        }
    }

    /// One live sync segment's transaction: places `events` at `room`'s live end and saves `flows` as EI does.
    func liveSync(_ room: RoomId, _ events: [TestEvent], flows: [TestFlow]) async throws {
        let stored = try flows.map { try $0.stored() }
        try await write(LedgerOrigins.live()) { txn throws(StoreFailure) in
            _ = try LedgerFixture.syncMerge(room, events, limited: false, in: &txn)
            for flow in stored {
                try VerificationFlowStore.save(flow, own: Self.me, in: &txn)
            }
        }
    }

    /// The sound of every presented row's request, by decision; a row without a payload has none to read.
    func sounds() async throws -> [PresentedSound] {
        try await read { snapshot throws(StoreFailure) in
            var sounds: [PresentedSound] = []
            for row in try LedgerInspection.presented(in: snapshot).sorted(by: { $0.decisionSeq < $1.decisionSeq }) {
                if let request = try LedgerInspection.request(of: row, in: snapshot) {
                    sounds.append(PresentedSound(category: request.category, sound: request.sound))
                }
            }
            return sounds
        }
    }
}

/// A test flow as EI stores it.
extension TestFlow {
    /// The stored flow with fresh secrets.
    func stored() throws -> StoredFlow {
        StoredFlow(
            identity: FlowIdentity(id: try FlowID(id), transport: transport, role: role, peerUser: peer, peerDevice: device, pinned: nil),
            state: VerificationFlowState(phase: phase, seen: []), startedAt: expiresAt.advanced(by: .seconds(-120)), expiresAt: expiresAt,
            secrets: try FlowSecrets.generate())
    }
}

/// What one presented row is and how it sounds.
struct PresentedSound: Sendable, Equatable {
    /// A message or an alert.
    let category: NotificationCategory
    /// Its sound.
    let sound: NotificationSound
}
