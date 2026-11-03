import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation

/// One production `ProcessRuntime` of a `RuntimeScenario` running until stopped, with the owning `AccountRuntime` of
/// one device: the room-list scenarios over tuwunel (DC 10.5) start one, read the store through the owner's readers,
/// and wait only on commits (`CommitWait`) and ownership changes, never on a clock. A wait for a commit fails at once
/// when the scenario's work went idle (no tracked task busy, no request out) without making it, naming what the
/// clocks held, instead of hanging until the runner's watchdog.
struct HeldRoomRun: Sendable {
    /// The runtime.
    let runtime: ProcessRuntime
    /// The task running it.
    let running: Task<Void, Never>
    /// The device's owning runtime.
    let owner: AccountRuntime
    /// The scenario's clocks, whose activity tells when the work is idle.
    let clocks: TestTimeSource

    /// Starts a runtime over `scenario`'s environment and returns once it owns `device`'s account.
    static func start(_ scenario: RuntimeScenario, owning device: RuntimeDevice) async throws -> HeldRoomRun {
        let runtime = try scenario.processRuntime()
        let changes = runtime.coordinator.stateChanges()
        let running = Task { await runtime.run() }
        let key = device.account.key
        if let owner = await runtime.coordinator.runtime(of: key) {
            return HeldRoomRun(runtime: runtime, running: running, owner: owner, clocks: scenario.clocks)
        }
        for await _ in changes {
            if let owner = await runtime.coordinator.runtime(of: key) {
                return HeldRoomRun(runtime: runtime, running: running, owner: owner, clocks: scenario.clocks)
            }
        }
        await runtime.quit(.terminating)
        await running.value
        throw HeldRoomRunError.neverOwned
    }

    /// Quits the runtime and waits for it to end.
    func stop() async {
        await runtime.quit(.terminating)
        await running.value
    }

    /// The first non-nil value of `read` over a snapshot, read now and after each commit of the account; fails with
    /// `HeldRoomRunError.idle` when the scenario's work went idle and the read still finds nothing.
    func until<Value: Sendable>(_ what: String, _ read: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value?)
        async throws -> Value
    {
        let readers = owner.readers
        do {
            return try await PendingWaits.shared.awaiting(what) { () async throws(CommitWaitFailure<StoreFailure>) -> Value in
                try await CommitWait.until(feed: owner.feed, idle: clocks.activity) { () async throws(StoreFailure) -> Value? in
                    try await readers.read(read).value
                }
            }
        } catch .idle {
            throw HeldRoomRunError.idle(what, clocks: clocks.report.description)
        } catch .read(let failure) {
            throw failure
        } catch {
            throw HeldRoomRunError.stoppedWaiting(what)
        }
    }

    /// Submits `payload` to the account's inbox on `lane`, as the window does, and wakes the importer.
    func submit<Payload: CommandPayload>(_ payload: Payload, lane: Lane) async throws {
        _ = try await owner.submitter.submit(try Command(payload, lane: lane, origin: .ui))
        owner.commandsSubmitted()
    }
}

/// The rooms of a scenario as the room list and `RoomFacts` show them.
struct HeldView: Sendable, Equatable {
    /// Each room's hold.
    let holds: [RoomId: RoomHold]
    /// The listed rooms with their standing.
    let listed: [RoomId: RoomListStanding]

    /// The view of `rooms` in `snapshot` for `account`.
    static func read(_ rooms: [RoomId], account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> HeldView {
        var holds: [RoomId: RoomHold] = [:]
        for room in rooms {
            holds[room] = try RoomFacts(account: account).hold(of: room, in: snapshot)
        }
        var listed: [RoomId: RoomListStanding] = [:]
        for row in try snapshot.query(HeldListProbe.all, NoBindings()) where rooms.contains(row.room) {
            listed[row.room] = row.standing
        }
        return HeldView(holds: holds, listed: listed)
    }
}

/// Why a held-room scenario could not go on.
enum HeldRoomRunError: Error {
    /// The runtime ended before it owned the account.
    case neverOwned
    /// A wait ended (its task cancelled or the feed closed) before it found what it waited for.
    case stoppedWaiting(String)
    /// The work went idle before the wait found what it waited for; `clocks` is what the scenario's clocks held then.
    case idle(String, clocks: String)
}

extension RuntimeScenario {
    /// A second session of `device`'s user, as another client of the user (nio) logs in.
    func secondSession(of device: RuntimeDevice) async throws -> TestAccount {
        let user = device.user
        let login = try await server.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(user.userID.rawValue)],
                    "password": .string(user.password),
                ]),
            as: nil
        ).requiring(status: 200..<300, path: "login").document().root
        return TestAccount(
            userID: user.userID, deviceID: try login.decode(DeviceId.self, at: "device_id"),
            accessToken: try login.decode(String.self, at: "access_token"), password: user.password)
    }

    /// Leaves `room` as `device`'s user directly at the server, as another client of the user does.
    func leave(_ room: RoomId, as device: RuntimeDevice) async throws {
        let path = "/_matrix/client/v3/rooms/\(room.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? room.rawValue)/leave"
        _ = try await HarnessHTTP(baseURL: server.serverURL).send(RawAdminRequest(method: .post, path: path, body: [:]), bearer: device.user.accessToken)
            .requiring(status: 200..<300, path: "leave")
    }

    /// Makes `device`'s stopped store lose continuity at its next start, as a build with another live filter does: the
    /// stored filter digest no longer matches, so the engine runs DC 6.8's procedure and asks for a skeleton.
    func loseContinuity(of device: RuntimeDevice) async throws {
        let store = StoreLocation(root: paths, account: device.account.key)
        let lease = try await FileLeaseAcquirer(modules: try AccountComposition.accountModules()).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: custodian.sealingKey(for: device.account.key), feed: ChangeFeed())
        _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            try txn.execute(FilterDigestOverwrite.stale, NoBindings(), effect: .bookkeeping)
        }
        await writer.release()
    }
}

/// The stream's phase and continuity epoch.
struct StreamStanding: Sendable, Equatable, SQLRowDecodable {
    /// `sync_position.stream_phase`.
    let phase: Int64
    /// `sync_position.continuity_epoch`.
    let epoch: Int64

    /// A standing from its parts.
    init(phase: Int64, epoch: Int64) {
        self.phase = phase
        self.epoch = epoch
    }

    /// Decodes `stream_phase, continuity_epoch`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        phase = try row.int64(0)
        epoch = try row.int64(1)
    }
}

/// Reads the stream's standing.
enum StreamStandingProbe: StoreQuery {
    /// The one row.
    case current

    /// None.
    typealias Bindings = NoBindings
    /// The standing.
    typealias Row = StreamStanding

    /// The SQL.
    var sql: StaticString { "SELECT stream_phase, continuity_epoch FROM sync_position" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Overwrites the stored live-filter digest with one no build computes.
private enum FilterDigestOverwrite: StoreStatement {
    /// The overwrite.
    case stale

    /// None.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "UPDATE sync_position SET filter_digest = x'00'" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One listed room with its standing.
struct HeldListRow: Sendable, SQLRowDecodable {
    /// The room.
    let room: RoomId
    /// Member or held.
    let standing: RoomListStanding

    /// Decodes `room_id, kind`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let room = try? RoomId(try row.text(0)) else {
            throw row.failure(0, .outOfRange)
        }
        self.room = room
        switch try row.optionalInt64(1) {
        case .none: standing = .member
        case .some(let code):
            guard let kind = HeldKind(rawValue: code) else {
                throw row.failure(1, .unknownCode(code))
            }
            standing = .held(kind)
        }
    }
}

/// Every listed room with its hold.
enum HeldListProbe: StoreQuery {
    /// Every row.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// One row.
    typealias Row = HeldListRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id, h.kind FROM room_list_entry AS e JOIN room_ref AS r ON r.room_nid = e.room_nid
        LEFT JOIN held_room AS h ON h.room_nid = e.room_nid ORDER BY e.sort_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
