import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import FabricWork

/// The writes of the other inputs counts read: account data (push rules, the marked-unread flag), own
/// membership changes and state deltas, and the recount job.
extension UnreadFixture {
    /// Writes the global `m.push_rules` document and marks `pushRules` at the account, as the sync pipeline
    /// does when the rules change.
    func setPushRules(_ content: String) async throws {
        try await write { txn throws(StoreFailure) in
            try txn.execute(
                TestGlobalAccountData.upsert, Parameters("m.push_rules", Array(content.utf8)), effect: .changes([.pushRules: [.account]]))
        }
    }

    /// Stores a room account-data document received from the server through the room ingest's own path
    /// (`RoomAccountDataIngest`), which marks `accountData` at the room.
    func setRoomAccountData(_ room: RoomId, type: String, content: String) async throws {
        let document = try Self.roomAccountData(type: type, content: content)
        try await write { txn throws(StoreFailure) in
            try RoomAccountDataIngest.apply([document], room: room, account: Self.me, in: &txn)
        }
    }

    /// Applies a definitive own membership, as an intent outcome does.
    func applyOwnMembership(_ membership: OwnMembership, room: RoomId) async throws {
        try await write { txn throws(StoreFailure) in
            _ = try RoomStateIngest(account: Self.me).applyOwnMembership(membership, room: room, in: &txn)
        }
    }

    /// Applies a room delta's state (legacy `state` replayed with the timeline's state events) inside the room's
    /// savepoint.
    func applyState(_ delta: RoomDelta) async throws {
        try await write { txn throws(StoreFailure) in
            try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                _ = try RoomStateIngest(account: Self.me).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
        }
    }

    /// Drains the recount job chunk by chunk; returns the rooms recounted.
    func drainRecount() async throws -> Int {
        let job = UnreadRecountJob(counts: counts)
        var processed = 0
        while case .chunk(let plan) = try await read({ txn throws(StoreFailure) in try job.prepareChunk(txn) }) {
            let output = try await job.compute(plan)
            let outcome = try await write { txn throws(StoreFailure) in try job.commit(output, in: &txn) }
            guard case .progressed(let count) = outcome else {
                break
            }
            processed += count
        }
        return processed
    }
}

/// Writes a global account-data document the way the sync pipeline stores it.
enum TestGlobalAccountData: StoreStatement {
    /// Insert or replace.
    case upsert

    /// Type and content.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO account_data (scope, room_nid, type, content, decode, updated_commit) VALUES (1, -1, ?1, ?2, 1, 1)
        ON CONFLICT (scope, room_nid, type) DO UPDATE SET content = excluded.content
        """
    }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}

/// Writes a room account-data document the way the sync pipeline stores it.
enum TestRoomAccountData: StoreStatement {
    /// Insert or replace.
    case upsert

    /// Room, type and content.
    typealias Bindings = Parameters<Int64, String, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO account_data (scope, room_nid, type, content, decode, updated_commit)
        VALUES (2, ?1, ?2, ?3, 1, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (scope, room_nid, type) DO UPDATE SET content = excluded.content, updated_commit = excluded.updated_commit
        """
    }
    /// `sync`.
    var module: SchemaModuleID { SyncModule.id }
}
