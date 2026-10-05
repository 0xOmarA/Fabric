import FabricCore
import FabricStore
import FabricSync
import FabricWork
import Foundation

/// Runs one `sync.repairRoom` step at a time against tuwunel, the way the intent engine runs them (a local step
/// in one fenced transaction, the remote read outside any transaction followed by its record), so a test can
/// look at the spill file between `fetchState` and `applyState`.
struct StepwiseRepair {
    /// The store and the server.
    let fixture: HistoryFixture
    /// The kind under test, built as the runtime builds it.
    private let kind: RepairRoomKind
    /// The step that runs next.
    private(set) var step: RepairStep = .capture
    /// The payload it runs with.
    private(set) var payload: RepairRoomPayload
    /// Where the repair stands.
    private(set) var state: StepwiseRepairState = .running

    /// A user-requested repair of `room`.
    init(_ fixture: HistoryFixture, room: RoomId) {
        self.fixture = fixture
        let net = fixture.net
        kind = RepairRoomKind(
            steps: StateSnapshotSteps(
                sender: net.coordinator, account: net.account, readers: fixture.readers, paths: fixture.store.paths,
                ingest: RoomStateIngest(account: fixture.alice)),
            account: fixture.alice, projections: fixture.projections)
        payload = RepairRoomPayload(intent: .random(), room: room, reason: .userRequested)
    }

    /// Runs the next step.
    mutating func advance() async throws {
        guard case .running = state else {
            return
        }
        let kind = self.kind
        let current = step
        let input = payload
        let result: StepResult<RepairStep, RepairRoomPayload>
        switch kind.placement(of: current) {
        case .local:
            result = try await fixture.write { txn throws(StoreFailure) in try kind.runLocal(current, input, in: &txn) }
        case .remote:
            let response = try await kind.runRemote(current, input, trace: .random())
            result = try await fixture.write { txn throws(StoreFailure) in try kind.record(current, response, input, in: &txn) }
        }
        switch result {
        case .next(let next, let nextPayload):
            step = next
            payload = nextPayload
        case .succeeded:
            state = .succeeded
        case .failed(let reason):
            state = .failed(reason)
        case .awaitObservation, .park:
            state = .failed(.localFault)
        }
    }

    /// Runs steps until the repair ends, at most `limit` of them.
    mutating func finish(limit: Int = 1_000) async throws {
        var remaining = limit
        while case .running = state, remaining > 0 {
            try await advance()
            remaining -= 1
        }
    }

    /// This repair's spill file.
    var spillFile: URL {
        fixture.store.paths.spillFile(.intent(idBytes: payload.intent.bytes))
    }

    /// The names of every file in the account's `staging/spill/`.
    var spillDirectory: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: fixture.store.paths.spill.path(percentEncoded: false))) ?? []
    }
}

/// Where a stepwise repair stands.
enum StepwiseRepairState: Equatable {
    /// More steps follow.
    case running
    /// It succeeded.
    case succeeded
    /// It failed.
    case failed(TerminalReason)
}
