import FabricAccount
import FabricCore
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// The user's "Repair room" through the production owner composition of the agent on a manual time source (DC 6.9,
/// backbone 4.2): the command goes to the account's inbox through the process's submitter (`ProcessAccounts`, as the
/// host's `repair` line does), the owner's import loop imports it on the wakeup the submission pulls, and the intent
/// engine sends the repair's first step, the room's state read (`GET /rooms/{room}/state`), which the silent server
/// holds and records. Each test reads the server's record once the runtime settled, so a command that was never
/// imported, or whose repair never started, fails at once.
@Suite(.scratchDirectory)
struct RepairImportTests {
    /// One repair submitted to an owned account is imported and reads its room's state, once.
    @Test func repairSubmittedToAnOwnedAccountReadsTheRoomsStateOnce() async throws {
        // Arrange
        let time = ManualTimeSource()
        let room = try RoomId("!repair-one:fabric.test")
        let owner = try await RepairOwner.start(time: time, rooms: [room])

        // Act
        try await owner.submitRepair(of: room)
        await time.settle()
        let reads = owner.unit.server.stateReads
        await owner.quit()

        // Assert
        #expect(reads == [room])
    }

    /// The second repair is written to the inbox while the import pass of the first holds its account-store commit (it
    /// read the inbox before the second row existed): the pass imports the first, and the wakeup the second pulled
    /// meanwhile runs the next pass, which imports it.
    @Test func repairSubmittedWhileAnImportPassRunsIsImportedByTheNextPass() async throws {
        // Arrange
        let time = ManualTimeSource()
        let first = try RoomId("!repair-first:fabric.test")
        let second = try RoomId("!repair-second:fabric.test")
        let owner = try await RepairOwner.start(time: time, rooms: [first, second])
        let pause = CrashPause()

        // Act
        owner.scope.arm(CrashScopeRule(name: "store.beforeCommit", match: .every, action: .pause(pause)))
        try await owner.submitRepair(of: first)
        _ = await pause.arrival()
        owner.scope.disarm(name: "store.beforeCommit")
        try await owner.submitRepair(of: second)
        pause.release()
        await time.settle()
        let reads = owner.unit.server.stateReads
        await owner.quit()

        // Assert
        #expect(Set(reads) == [first, second])
        #expect(reads.count == 2)
    }

    /// Three repairs submitted back to back, with no settling between them: their wakeups (each submission's pull and
    /// its `commandsSubmitted`, and each import commit's drain wakeup) coalesce in buffers of one, and every command is
    /// still imported exactly once, one repair intent per room, none of whose state reads is sent twice. (The silent
    /// server never answers, so the fetch pool's pacing may keep a third read waiting; the import is what is judged.)
    @Test func repairsSubmittedBackToBackCoalesceTheirWakeupsAndAreEachImportedOnce() async throws {
        // Arrange
        let time = ManualTimeSource()
        let rooms = try ["!repair-a:fabric.test", "!repair-b:fabric.test", "!repair-c:fabric.test"].map { try RoomId($0) }
        let owner = try await RepairOwner.start(time: time, rooms: rooms)

        // Act
        for room in rooms {
            try await owner.submitRepair(of: room)
        }
        await time.settle()
        let repairs = try await owner.repairIntents()
        let reads = owner.unit.server.stateReads
        await owner.quit()

        // Assert
        #expect(repairs == rooms.count)
        #expect(Set(reads).isSubset(of: Set(rooms)))
        #expect(reads.count == Set(reads).count)
        #expect(!reads.isEmpty)
    }
}

/// An agent process owning one signed-in, initialised account of a `RuntimeUnit`, its run inside a crash scope over the
/// unit's data root (so a test can pause one of its commits), settled before a test acts.
private final class RepairOwner: Sendable {
    /// The unit.
    let unit: RuntimeUnit
    /// The account.
    let account: AccountKey
    /// The crash scope the agent's tasks reach their points in.
    let scope: CrashScope
    /// The agent's process runtime.
    private let agent: ProcessRuntime
    /// The agent's run.
    private let running: Task<Void, Never>

    /// The owner of its parts.
    private init(unit: RuntimeUnit, account: AccountKey, scope: CrashScope, agent: ProcessRuntime, running: Task<Void, Never>) {
        self.unit = unit
        self.account = account
        self.scope = scope
        self.agent = agent
        self.running = running
    }

    /// Signs an account in whose store holds `rooms` as joined with all their state known (a repair captures only a room
    /// the store knows, DC 6.9), runs the agent inside a new crash scope until it owns the account, and settles.
    static func start(time: ManualTimeSource, rooms: [RoomId]) async throws -> RepairOwner {
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn()
        let me = account.userId
        let peer = try UserId("@bob:fabric.test")
        let deltas = try rooms.map { room in try PolicyLaunch.joined(room, members: [me, peer], creator: peer, visibility: "shared") }
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in
            try txn.setLifecycle(.initialized)
            let ingest = RoomStateIngest(account: me)
            for delta in deltas {
                try txn.isolated(.room(delta.room)) { txn throws(StoreFailure) in
                    _ = try ingest.apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
                }
            }
        }
        let agent = try unit.processRuntime()
        let states = OwnershipRecorder(agent.coordinator, account: account.key)
        let scope = CrashScope(world: unit.paths.root)
        let running = CrashPoints.$scope.withValue(scope) {
            time.activity.root("test.agent") { await agent.run() }
        }
        await states.waitForOwning()
        await time.settle()
        return RepairOwner(unit: unit, account: account.key, scope: scope, agent: agent, running: running)
    }

    /// Submits the user's "Repair room" for `room` through the process's submitter, as the host's `repair` line does.
    func submitRepair(of room: RoomId) async throws {
        guard case .submitter(let submitter) = await agent.accounts.submitter(for: account) else {
            throw RepairOwnerError.noSubmitter
        }
        let command = try Command(RepairRoomCommand(room: room), lane: .independent, origin: .ui)
        _ = try await CrashPoints.$scope.withValue(scope) { () async throws -> CommandReceipt in
            try await submitter.submit(command)
        }
    }

    /// The `sync.repairRoom` intents the account's store holds now, read through the owner's readers.
    func repairIntents() async throws -> Int {
        guard let runtime = await agent.coordinator.runtime(of: account) else {
            throw RepairOwnerError.notOwned
        }
        return try await runtime.readers.read { snapshot throws(StoreFailure) in
            try snapshot.query(RepairIntentQuery.ofKind, RepairRoomKind.id.rawValue).count
        }.value
    }

    /// The agent quits.
    func quit() async {
        await agent.quit(.terminating)
        await running.value
    }
}

/// Why a repair owner could not act.
private enum RepairOwnerError: Error {
    /// The process found no submitter for the account.
    case noSubmitter
    /// The process does not own the account.
    case notOwned
}

/// The intents of one kind in an account store.
private enum RepairIntentQuery: StoreQuery {
    /// By kind.
    case ofKind

    /// The kind.
    typealias Bindings = String
    /// The intent ID's bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE kind = ?" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

