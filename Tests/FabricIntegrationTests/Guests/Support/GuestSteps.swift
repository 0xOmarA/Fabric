import FabricAPI
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricWork
import Foundation

/// The read-position steps the upgrade-elsewhere scenarios use (DC 9.10, 11.5): a guest's read positions are held on
/// the Mac while it is a guest.
enum GuestPositions {
    /// Marks `room` read up to `event` through the guest owner's production submitter.
    static func markRead(_ event: EventId, in room: RoomId, run: GuestRun) async throws {
        try await submit(
            MarkReadCommand(room: room, event: event, thread: .unthreaded, receipt: .read, evidence: ReadEvidence(userAction: .markRoomRead)),
            lane: room, run: run)
    }

    /// Submits `payload` on `room`'s serial lane.
    static func submit<Payload: CommandPayload>(_ payload: Payload, lane room: RoomId, run: GuestRun) async throws {
        let owner = try await run.scenario.owner(of: run.account, in: run.runtime)
        _ = try await owner.submitter.submit(try Command(payload, lane: .serial(.room(room)), origin: .ui))
    }

    /// Waits until the guest's store has placed `events`.
    static func waitUntilPlaced(_ events: [EventId], of run: GuestRun) async throws {
        let readers = try run.scenario.readers(of: run.account)
        let ids = events.map(\.rawValue)
        _ = try await eventuallyFinds("the guest's store placed the messages", timeout: .seconds(60)) {
            let placed = try await readers.read { snapshot throws(StoreFailure) in
                var all = true
                for id in ids where try snapshot.query(PlacedProbe.event, id).isEmpty {
                    all = false
                }
                return all
            }.value
            return placed ? true : nil
        }
    }

    /// Waits until the guest's outbox holds `count` rows and returns them.
    static func waitForOutbox(count: Int, of run: GuestRun) async throws -> [String] {
        try await eventuallyFinds("the guest's outbox holds its positions", timeout: .seconds(60)) {
            let rows = try await outbox(of: run)
            return rows.count >= count ? rows : nil
        }
    }

    /// The guest's outbox rows as `room event` text, in order.
    static func outbox(of run: GuestRun) async throws -> [String] {
        let readers = try run.scenario.readers(of: run.account)
        return try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(OutboxProbe.rows, NoBindings()) }.value
    }
}

/// The room steps of the gate scenarios the upgrade-elsewhere scenarios reuse.
enum GuestGates {
    /// An encrypted room that allows guests, created by `member`.
    static func encryptedRoom(as member: TestAccount, in scenario: GuestScenario) async throws -> RoomId {
        let body: JSONValue = [
            "preset": "public_chat",
            "initial_state": [
                ["type": "m.room.guest_access", "state_key": "", "content": ["guest_access": "can_join"]],
                ["type": "m.room.encryption", "state_key": "", "content": ["algorithm": "m.megolm.v1.aes-sha2"]],
            ],
        ]
        let text = try await scenario.instance.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: body), as: member)
            .requiring(status: 200..<300, path: "createRoom").document().root.decode(String.self, at: "room_id")
        return try RoomId(text)
    }
}

/// The salvage steps of the replacement scenarios.
enum GuestSalvage {
    /// Waits until the store `readers` read holds a decryption of `event`; its body.
    static func waitForDecryption(_ event: EventId, readers: ReaderPool) async throws -> String {
        try await eventuallyFinds("the store decrypted the message", timeout: .seconds(90)) {
            try await readers.read { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(event, snapshot) }.value
        }
    }
}

extension GuestRun {
    /// A second runtime over the same environment that owns `run`'s guest again, as a relaunch of the app does.
    static func relaunch(_ run: GuestRun) async throws -> GuestRun {
        let runtime = try run.scenario.processRuntime()
        let changes = OwnershipLog(runtime.coordinator.stateChanges())
        let running = Task { await runtime.run() }
        _ = try await run.scenario.owner(of: run.account, in: runtime)
        let again = GuestRun(
            scenario: run.scenario, runtime: runtime, running: running, account: run.account, row: run.row, changes: changes, tokenText: run.tokenText)
        try await again.waitForSync(after: try await run.scenario.proxy.logMark())
        return again
    }
}

extension GuestRooms {
    /// Sends a text message as `member` and returns its event ID.
    static func send(_ body: String, in room: RoomId, as member: TestAccount, scenario: GuestScenario) async throws -> EventId {
        let path = "/_matrix/client/v3/rooms/\(encoded(room.rawValue))/send/m.room.message/\(UUID().uuidString)"
        let text = try await scenario.instance.request(
            RawAdminRequest(method: .put, path: path, body: ["msgtype": "m.text", "body": .string(body)]), as: member
        ).requiring(status: 200..<300, path: "send").document().root.decode(String.self, at: "event_id")
        return try EventId(text)
    }
}

/// Whether an event is placed in a sequence.
private enum PlacedProbe: StoreQuery {
    /// By event ID.
    case event

    /// The event ID.
    typealias Bindings = String
    /// The ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT e.event_id FROM event_ref AS e JOIN timeline_item AS ti ON ti.event_nid = e.event_nid WHERE e.event_id = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The guest store's read-receipt outbox rows.
private enum OutboxProbe: StoreQuery {
    /// Every receipt row as `room event`.
    case rows

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row.
    typealias Row = String

    /// The SQL: kind 1 is a public read receipt.
    var sql: StaticString {
        """
        SELECT r.room_id || ' ' || e.event_id FROM receipt_outbox AS o JOIN room_ref AS r ON r.room_nid = o.room_nid
        JOIN event_ref AS e ON e.event_nid = o.event_nid WHERE o.kind = 1 ORDER BY r.room_id
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
