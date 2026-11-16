import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricWork
import Foundation

/// Runs one `sync.repairRoom` step at a time, the way the intent engine does (a local step in one fenced
/// transaction, a remote step outside any transaction followed by its record, the payload persisted as JSON
/// between steps), so a test can interleave other commits between the steps and count each step's transactions.
struct RepairDriver {
    /// The store and kinds.
    let fixture: PaginationFixture
    /// The step that runs next.
    private(set) var step: RepairStep
    /// The payload it runs with.
    private(set) var payload: RepairRoomPayload
    /// Where the repair stands.
    private(set) var state: RepairDriverState = .running
    /// Every transaction the driver ran, in order, by the step it belonged to.
    private(set) var transactions: [RepairTransaction] = []

    /// A new repair of the fixture's room for `reason`.
    init(_ fixture: PaginationFixture, reason: RoomAnomaly = .userRequested) {
        self.fixture = fixture
        step = .capture
        payload = RepairRoomPayload(intent: .random(), room: fixture.room.room, reason: reason)
    }

    /// A driver that picks up `interrupted` where its last committed step left it: the step and payload a new owner
    /// reads from the intent's row after a crash or a handover (a step whose transaction failed committed nothing, so
    /// the row still holds its input), with an empty transaction log.
    init(resuming interrupted: RepairDriver) {
        fixture = interrupted.fixture
        step = interrupted.step
        payload = interrupted.payload
    }

    /// Runs the next step.
    mutating func advance() async throws {
        guard case .running = state else {
            return
        }
        let kind = fixture.repair
        let current = step
        let input = payload
        let result: StepResult<RepairStep, RepairRoomPayload>
        switch kind.placement(of: current) {
        case .local:
            result = try await fixture.write { txn throws(StoreFailure) in try kind.runLocal(current, input, in: &txn) }
            transactions.append(RepairTransaction(step: current))
        case .remote:
            let response = try await kind.runRemote(current, input, trace: .random())
            result = try await fixture.write { txn throws(StoreFailure) in try kind.record(current, response, input, in: &txn) }
            transactions.append(RepairTransaction(step: current))
        }
        switch result {
        case .next(let next, let nextPayload):
            step = next
            payload = try RepairRoomPayload(json: try JSONDocument.parse(nextPayload.jsonValue().encoded()).root)
        case .succeeded:
            state = .succeeded
        case .failed(let reason):
            state = .failed(reason)
        case .nextAfter, .awaitObservation, .park:
            state = .failed(.localFault)
        }
    }

    /// Runs steps until the repair ends.
    mutating func finish() async throws {
        var guardCount = 0
        while case .running = state, guardCount < 10_000 {
            try await advance()
            guardCount += 1
        }
    }

    /// The spill file of this repair.
    var spillFile: URL {
        fixture.schema.store.paths.spillFile(.intent(idBytes: payload.intent.bytes))
    }
}

/// Where a driven repair stands.
enum RepairDriverState: Sendable, Equatable {
    /// More steps follow.
    case running
    /// It succeeded.
    case succeeded
    /// It failed.
    case failed(TerminalReason)
}

/// One transaction of a driven repair.
struct RepairTransaction: Sendable, Equatable {
    /// The step.
    let step: RepairStep
}

/// State events served by the scripted `/state`.
enum ScriptedState {
    /// The room's `m.room.create` and member events of `members` users, the first `joined` of them joined (all unless
    /// given) and the rest left, as a server's state lists every user who was ever a member.
    static func room(_ server: ServerRoom, members: Int, joined: Int? = nil, name: String? = nil) -> [JSONValue] {
        let create: JSONValue = [
            "event_id": .string("$\(server.tag)e0"), "room_id": .string(server.room.rawValue), "sender": "@peer:server.example",
            "type": "m.room.create", "state_key": "", "origin_server_ts": 1_700_000_000_000,
            "content": ["creator": "@peer:server.example", "room_version": "10"],
        ]
        let memberEvents: [JSONValue] = (0..<members).map { index in
            [
                "event_id": .string("$\(server.tag)m\(index)"), "room_id": .string(server.room.rawValue), "sender": .string("@u\(index):server.example"),
                "type": "m.room.member", "state_key": .string("@u\(index):server.example"), "origin_server_ts": 1_700_000_000_001,
                "content": ["membership": .string(index < (joined ?? members) ? "join" : "leave"), "displayname": .string("User \(index)")],
            ]
        }
        let nameEvent: [JSONValue] =
            name.map { name in
                [
                    [
                        "event_id": .string("$\(server.tag)name"), "room_id": .string(server.room.rawValue), "sender": "@peer:server.example",
                        "type": "m.room.name", "state_key": "", "origin_server_ts": 1_700_000_000_002, "content": ["name": .string(name)],
                    ]
                ]
            } ?? []
        return [create] + memberEvents + nameEvent
    }
}
