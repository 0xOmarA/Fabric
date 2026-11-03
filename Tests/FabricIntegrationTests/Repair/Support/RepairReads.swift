import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricWork
import Foundation

/// What the repair tests read from Alice's store and from tuwunel (DC 6.9): the room's quarantine rows and
/// health, its state keys beside the server's `/state`, its summary and counts, and the actions that drive a
/// repair (receipts and account data written on the server, the production audit, the residue fault).
extension RoomHistoryScenario {
    /// The room's `quarantine` row.
    func quarantine(of room: RoomId) async throws -> QuarantineState {
        try await read { snapshot throws(StoreFailure) in try snapshot.quarantine(of: .room(room)) }
    }

    /// The keys of the room's `quarantine_item` rows.
    func quarantineItemKeys(of room: RoomId) async throws -> [String] {
        try await write { txn throws(StoreFailure) in try txn.quarantineItems(of: .room(room)).map(\.key.rawValue) }
    }

    /// The room's health.
    func health(of room: RoomId) async throws -> RoomHealth {
        try await read { snapshot throws(StoreFailure) in try RoomHealthStore.health(of: room, in: snapshot) }
    }

    /// The room's summary.
    func summary(of room: RoomId) async throws -> RoomSummaryLookup {
        try await read { snapshot throws(StoreFailure) in try RoomSummaryRead.summary(of: room, in: snapshot) }
    }

    /// The room's unread counts.
    func unread(of room: RoomId) async throws -> RoomCountsReading {
        let me = alice
        return try await read { snapshot throws(StoreFailure) in try UnreadRead.counts(of: room, account: me, in: snapshot) }
    }

    /// The room's stored state keys as `type|state_key|event_id`, sorted.
    func storedState(of room: RoomId) async throws -> [String] {
        try await read { snapshot throws(StoreFailure) in try snapshot.query(StoredStateQuery.ofRoom, room.rawValue) }.sorted()
    }

    /// tuwunel's `GET /rooms/{roomId}/state` as Alice, as `type|state_key|event_id`, sorted.
    func serverState(of room: RoomId) async throws -> [String] {
        let response = try await net.server.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state"), as: net.alice
        ).requiring(status: 200..<300, path: "state")
        return try response.document().root.elements().map { event in
            "\(try event.decode(String.self, at: "type"))|\(try event.decode(String.self, at: "state_key"))|\(try event.decode(String.self, at: "event_id"))"
        }.sorted()
    }

    /// The live `sync.repairRoom` intent of `room`: asking to enqueue one returns the intent that holds the
    /// room's key (DC 6.9), so nothing new is created while a repair is queued.
    func liveRepair(of room: RoomId) async throws -> IntentID {
        let anomalies = self.anomalies
        return try await write { txn throws(StoreFailure) in
            try anomalies.enqueueRepair(of: room, reason: .userRequested, id: .random(), source: .internalWork, trace: .random(), in: &txn)
        }
    }

    /// Overwrites the room's derived name, encryption display and counts, and deletes its `m.room.name` state
    /// row, as a store damaged by a bug would hold them; no projection runs (the statements mark nothing).
    func corruptNameEncryptionAndCounts(of room: RoomId) async throws {
        try await write { txn throws(StoreFailure) in
            for corruption in RoomCorruption.allCases {
                try txn.execute(corruption, room.rawValue, effect: .bookkeeping)
            }
        }
    }

    /// Posts `device`'s `m.read` receipt on `event` straight to tuwunel: Alice reading elsewhere, on a device Fabric
    /// is not.
    func sendReadReceipt(as device: TestAccount, on event: EventId, in room: RoomId) async throws {
        _ = try await net.server.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/rooms/\(room.rawValue)/receipt/m.read/\(event.rawValue)", body: [:]), as: device
        ).requiring(status: 200..<300, path: "receipt")
    }

    /// The names of the files in the account's `staging/spill/`, none when the folder was never made: a repair's
    /// `fetchState` spills tuwunel's `/state` there and its success removes the file (DC 18 "orphaned spill files").
    func spillFiles() throws -> [String] {
        let folder = store.paths.spill.path(percentEncoded: false)
        guard FileManager.default.fileExists(atPath: folder) else {
            return []
        }
        return try FileManager.default.contentsOfDirectory(atPath: folder)
    }

    /// Writes Alice's room account data `type` on the server.
    func putRoomAccountData(_ type: String, content: JSONValue, in room: RoomId) async throws {
        _ = try await net.server.request(
            RawAdminRequest(
                method: .put, path: "/_matrix/client/v3/user/\(alice.rawValue)/rooms/\(room.rawValue)/account_data/\(type)", body: content),
            as: net.alice
        ).requiring(status: 200..<300, path: "account_data")
    }

    /// Runs one cycle of the production audit, admitted at once: one chunk per room of Alice's store (tuwunel
    /// also joins her to its admin room, and the rooms' order depends on the sync response), each committed as
    /// the job commits it, until the cursor comes back to a room it already audited. Returns each audited
    /// room's mismatched projections.
    func auditCycle() async throws -> [RoomId: [ProjectionName]] {
        let job = ProjectionAuditJob(
            audit: ProjectionAudit(registry: try ProjectionRegistry(projections), readers: readers), anomalies: anomalies, pacing: AlwaysAdmitted())
        var audited: [RoomId: [ProjectionName]] = [:]
        while case .chunk(let plan) = try await read({ snapshot throws(StoreFailure) in try job.prepareChunk(snapshot) }),
            audited[plan.room] == nil
        {
            let output = try await job.compute(plan)
            guard case .progressed(processed: 1) = try await write({ txn throws(StoreFailure) in try job.commit(output, in: &txn) }) else {
                throw RepairFixtureError.refused("audit chunk of \(plan.room.rawValue)")
            }
            audited[plan.room] = output.mismatches
        }
        return audited
    }

    /// Runs `body` with `point` armed to fail for `body`'s tasks only (a crash scope over the fixture's store), so a
    /// test of the process that reaches the same point at the same moment goes on.
    @discardableResult
    func withFailing<Value>(_ point: String, _ body: () async throws -> Value) async throws -> Value {
        try await CrashPoints.withRules([CrashScopeRule(name: point, match: .every, action: .fail)], world: store.paths.directory) { _ in
            try await body()
        }
    }
}

/// What Bob writes for the repair tests.
extension HistoryFixture {
    /// Bob's mention of Alice, which the spec's `.m.rule.is_user_mention` highlights.
    func bobMentionsAlice(in room: RoomId) async throws -> EventId {
        let result = try await bob.peer.send(
            "send_event",
            [
                "room": .string(room.rawValue), "type": "m.room.message",
                "content": ["msgtype": "m.text", "body": "Alice, look", "m.mentions": ["user_ids": [.string(alice.rawValue)]]],
            ])
        return try EventId(try result.decode(String.self, at: "event_id"))
    }
}

/// An audit pacing that always admits.
struct AlwaysAdmitted: AuditPacing {
    /// Admitted.
    func admission() -> AuditAdmission {
        .admitted
    }

    /// Nothing to remember.
    func audited() {}
}

/// Why a repair-test action failed.
enum RepairFixtureError: Error {
    /// The server refused the named request.
    case refused(String)
}

/// Reads a room's state keys.
enum StoredStateQuery: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// `type|state_key|event_id`.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT s.type || '|' || s.state_key || '|' || r.event_id FROM room_state AS s JOIN event_ref AS r ON r.event_nid = s.event_nid
        WHERE s.room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The damage `corruptNameEncryptionAndCounts` writes.
enum RoomCorruption: StoreStatement, CaseIterable {
    /// The room's `m.room.name` state key is gone.
    case nameState
    /// The summary shows another name and claims encryption (its preview then reads as undecryptable, as an
    /// encrypted room's would).
    case summary
    /// The counts are far off.
    case counts

    /// The room ID.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .nameState:
            "DELETE FROM room_state WHERE room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1) AND type = 'm.room.name'"
        case .summary:
            """
            UPDATE room_summary SET display_name = CAST('{"named":"Corrupted"}' AS BLOB), name_source = 1, encryption = 3,
              preview_text = NULL, preview_state = 2
            WHERE room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1)
            """
        case .counts:
            "UPDATE room_unread SET unread = 99, notify = 99, highlight = 7 WHERE room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1)"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
