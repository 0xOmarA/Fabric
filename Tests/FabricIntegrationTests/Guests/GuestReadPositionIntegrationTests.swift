import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// A guest's read positions (DC 9.10, 11.5): held on the Mac while it is a guest, published once it is a member.
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(10)))
struct GuestReadPositionIntegrationTests {
    /// The guest reads two rooms and marks one unread through the production submitter: its counts drop, its outbox holds
    /// the positions with no `sync.publishMarker` intent (DC 9.10: none is created, so the coordinator's guest rule is
/// never what keeps them local), and no receipt, read-marker, account-data or typing request with its token reaches
/// the proxy;
    /// after a relaunch (a second runtime over the same environment) the positions are still held; after the in-place
    /// upgrade (`upgrade_emulation(old_token: .kept)`, weaker oracle, ES 4.2) the member owner publishes exactly one
    /// `m.read` receipt per room, at the newest position, which tuwunel accepts.
    @Test func guestReadPositionsStayLocalAndArePublishedAtUpgrade() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowedWithOperator)) { scenario in
            // Arrange
            let member = try await scenario.instance.registerUser(prefix: "host")
            let operator_ = try await scenario.instance.admin()
            let first = try await GuestRun.start(scenario)
            let rooms = [try await GuestRooms.joinOne(first, member: member), try await GuestRooms.joinOne(first, member: member)]
            var newest: [RoomId: EventId] = [:]
            for room in rooms {
                for index in 0..<3 {
                    newest[room] = try await GuestRooms.send("message \(index)", in: room, as: member, scenario: scenario)
                }
            }
            try await GuestPositions.waitUntilPlaced(Array(newest.values), of: first)
            let mark = try await scenario.proxy.logMark()

            // Act
            for room in rooms {
                try await GuestPositions.markRead(try #require(newest[room]), in: room, run: first)
            }
            try await GuestPositions.submit(SetMarkedUnreadCommand(room: rooms[1], flag: .yes), lane: rooms[1], run: first)
            let held = try await GuestPositions.waitForOutbox(count: rooms.count, of: first)
            try await first.waitForSync(after: try await scenario.proxy.logMark())
            let guestLog = try await scenario.proxy.log(since: mark).filter { $0.accessToken == first.tokenText }
            let publishing = try await GuestPositions.publishingIntents(of: first)
            await first.stop()
            let relaunched = try await GuestRun.relaunch(first)
            let heldAfterRelaunch = try await GuestPositions.outbox(of: relaunched)
            try await scenario.proxy.emulateGuestUpgrade(.inPlace, oldToken: .kept, operator: operator_, registrationToken: scenario.instance.registrationToken)
            let upgradeMark = try await scenario.proxy.logMark()
            let outcome = await relaunched.upgrade.attempt(
                relaunched.account, password: Passphrase("chosen-pw"), responder: UpgradeResponder(token: scenario.instance.registrationToken))
            let receipts = try await GuestPositions.waitForReceipts(count: rooms.count, since: upgradeMark, in: scenario)
            await relaunched.stop()

            // Assert
            #expect(held.count == rooms.count)
            #expect(heldAfterRelaunch == held)
            #expect(publishing == 0)
            #expect(guestLog.filter(GuestPositions.isMarkerRequest).isEmpty, "\(guestLog.filter(GuestPositions.isMarkerRequest).map(\.path))")
            #expect(outcome == .upgraded)
            #expect(Set(receipts.compactMap { $0.path.removingPercentEncoding }) == Set(rooms.map { room in
                "/_matrix/client/v3/rooms/\(room.rawValue)/receipt/m.read/\(newest[room]?.rawValue ?? "")"
            }))
            #expect(receipts.count == rooms.count)
            #expect(receipts.allSatisfy { $0.status == 200 })
        }
    }
}

/// The steps of the read-position scenario.
enum GuestPositions {
    /// Whether a logged request publishes a marker, a flag or typing.
    static func isMarkerRequest(_ entry: ProxyLogEntry) -> Bool {
        entry.path.contains("/receipt/") || entry.path.hasSuffix("/read_markers") || entry.path.contains("/account_data/")
            || entry.path.contains("/typing/")
    }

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

    /// The guest store's `sync.publishMarker` intents, in any state.
    static func publishingIntents(of run: GuestRun) async throws -> Int64 {
        let readers = try run.scenario.readers(of: run.account)
        return try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(PublishingProbe.count, NoBindings()).first ?? 0 }.value
    }

    /// The guest's outbox rows as `room event` text, in order.
    static func outbox(of run: GuestRun) async throws -> [String] {
        let readers = try run.scenario.readers(of: run.account)
        return try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(OutboxProbe.rows, NoBindings()) }.value
    }

    /// Waits until `count` receipt requests follow `mark` and returns them.
    static func waitForReceipts(count: Int, since mark: Int, in scenario: GuestScenario) async throws -> [ProxyLogEntry] {
        let proxy = scenario.proxy
        _ = try await eventuallyFinds("the member owner published the held receipts", timeout: .seconds(90)) {
            let found = try await proxy.log(since: mark).filter(isFinishedReceipt)
            return found.count >= count ? found : nil
        }
        try await Task.sleep(for: .seconds(3))
        return try await proxy.log(since: mark).filter(isFinishedReceipt)
    }

    /// Whether a logged request is an answered receipt.
    private static func isFinishedReceipt(_ entry: ProxyLogEntry) -> Bool {
        entry.method == "POST" && entry.path.contains("/receipt/") && entry.progress == .finished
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

/// The guest store's marker intents.
private enum PublishingProbe: StoreQuery {
    /// Their number.
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM intent WHERE kind = 'sync.publishMarker'" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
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
