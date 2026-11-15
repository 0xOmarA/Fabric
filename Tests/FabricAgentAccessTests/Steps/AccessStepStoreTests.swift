import FabricAgentAccess
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricWork
import Foundation
import Testing

/// `agent.sqlite`'s `access_step` rows (agent access 4.3, 4.7, CR-W12-107): a repeated insert keeps the first row, state
/// moves are compare-and-set, the open lookup sees only pending and allowed rows, closed rows past the newest 1,024 are
/// trimmed and open ones never, a version 2 file gains the table, and the writes hold at every crash boundary.
@Suite(.scratchDirectory)
struct AccessStepStoreTests {
    /// A row of step `number` in `state`, for alice's first account.
    static func row(_ number: UInt8, state: StepState = .pending, arguments: UInt8 = 3) -> AccessStepRow {
        AccessStepRow(
            id: try! StepID(bytes: Array(repeating: number, count: 16)), client: try! ClientKey(bytes: Array(repeating: 7, count: 16)),
            account: try! AccountKey("11111111111111111111111111111111"), kind: try! StepKindName("probe_step"), tool: try! CommandTag("step_probe"),
            arguments: try! ArgumentDigest(bytes: Array(repeating: arguments, count: 32)), command: try! CommandID(bytes: Array(repeating: number &+ 100, count: 16)),
            state: state, body: SealedStepBody(bytes: [number]), expiresAt: ServerInstant(milliseconds: 1_000))
    }

    /// The store under a fresh scratch folder.
    private static func store() async throws -> AgentStatusStore {
        try await AgentStatusStore.open(FabricPaths(root: try TestScratch.newFolder(named: "agent")), profile: .host)
    }

    /// A second insert of one step id keeps the first row and answers it; the row reads back by id and by command.
    @Test func repeatedInsertKeepsTheFirstRow() async throws {
        // Arrange
        let store = try await Self.store()
        let first = Self.row(1)
        let second = AccessStepRow(
            id: first.id, client: first.client, account: first.account, kind: first.kind, tool: first.tool, arguments: first.arguments,
            command: first.command, state: .pending, body: SealedStepBody(bytes: [9, 9]), expiresAt: first.expiresAt)

        // Act
        let stored = try await store.insertAccessStep(first)
        let again = try await store.insertAccessStep(second)
        let byCommand = try await store.accessStep(command: first.command)

        // Assert
        #expect(stored == first)
        #expect(again == first)
        #expect(byCommand == first)
    }

    /// A move happens only from one of the given states, so an Allow, a withdrawal and a submission that race leave one.
    @Test func movesAreCompareAndSet() async throws {
        // Arrange
        let store = try await Self.store()
        let step = try await store.insertAccessStep(Self.row(1))

        // Act
        let allowed = try await store.moveAccessStep(step.id, from: [.pending], to: .allowed)
        let refusedLate = try await store.moveAccessStep(step.id, from: [.pending], to: .refused)
        let done = try await store.moveAccessStep(step.id, from: [.allowed], to: .done)
        let withdrawnLate = try await store.moveAccessStep(step.id, from: [.pending, .allowed], to: .withdrawn)

        // Assert
        #expect([allowed, refusedLate, done, withdrawnLate] == [true, false, true, false])
        #expect(try await store.accessStep(step.id)?.state == .done)
    }

    /// The open lookup finds a pending or allowed step of the same client, account, tool and digest, and not a closed
    /// one or one of other arguments.
    @Test func openLookupSeesOnlyOpenStepsOfTheCall() async throws {
        // Arrange
        let store = try await Self.store()
        let closed = try await store.insertAccessStep(Self.row(1, state: .done))
        let open = try await store.insertAccessStep(Self.row(2, state: .allowed))
        _ = try await store.insertAccessStep(Self.row(3, arguments: 4))

        // Act
        let found = try await store.openAccessStep(client: open.client, account: open.account, tool: open.tool, arguments: open.arguments)
        let all = try await store.openAccessSteps()

        // Assert
        #expect(found == open)
        #expect(all.map(\.id) == [open.id, Self.row(3).id])
        #expect(!all.contains(closed))
    }

    /// Closed rows past the newest 1,024 are trimmed when a step is inserted; an open row is never trimmed.
    @Test func closedRowsPastTheNewestAreTrimmedAndOpenOnesKept() async throws {
        // Arrange
        let store = try await Self.store()
        let open = try await store.insertAccessStep(Self.row(0))
        let oldest = try await store.insertAccessStep(Self.row(1, state: .refused))
        for number in 0..<AgentStatusStore.retainedClosedAccessSteps {
            let id = [UInt8(number >> 24 & 0xFF), UInt8(number >> 16 & 0xFF), UInt8(number >> 8 & 0xFF), UInt8(number & 0xFF)] + Array(repeating: 0xEE, count: 12)
            _ = try await store.insertAccessStep(
                AccessStepRow(
                    id: try StepID(bytes: id), client: open.client, account: open.account, kind: open.kind, tool: open.tool, arguments: open.arguments,
                    command: try CommandID(bytes: Array(id.reversed())), state: .done, body: SealedStepBody(bytes: []), expiresAt: open.expiresAt))
        }

        // Act
        let oldestAfter = try await store.accessStep(oldest.id)
        let openAfter = try await store.accessStep(open.id)

        // Assert
        #expect(oldestAfter == nil)
        #expect(openAfter == open)
    }

    /// A version 2 file (with the operation index and no step table) opens at version 3, keeps its index rows and
    /// stores steps.
    @Test func versionTwoFileGainsTheStepTable() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "agent-v2"))
        let old = try await SharedDatabase.open(
            paths.agentStore, kind: .agentStatus, modules: try SchemaModuleSet([AgentModuleVersionTwo.self]), profile: .host
        ).database
        let entry = AccessOperationEntry(
            command: try CommandID(bytes: Array(repeating: 4, count: 16)), account: try AccountKey("11111111111111111111111111111111"),
            tool: try CommandTag("send_message"))
        try await old.write { txn throws(StoreFailure) in
            try txn.execute(VersionTwoIndexRow.insert, Parameters(entry.command.bytes, Array(entry.account.rawValue.utf8), entry.tool.rawValue))
        }

        // Act
        let store = try await AgentStatusStore.open(paths, profile: .host)
        let stored = try await store.insertAccessStep(Self.row(1))
        let index = try await store.accessOperation(entry.command)

        // Assert
        #expect(stored == Self.row(1))
        #expect(index == entry)
    }

    /// `CrashMatrix` over the step writes (docs/TESTING.md rule 5): killed at every boundary of two inserts and a move,
    /// once and again in recovery, the file opens and the recovery, which inserts both again and moves the first,
    /// leaves the first `allowed` and the second `pending`, each once.
    @Test func stepWritesHoldAtEveryBoundaryKilledOnceAndTwice() async throws {
        // Arrange
        let scenario = StepWrites()

        // Act
        let report = try await CrashMatrix.run(scenario: scenario) { _, states in
            states == [.allowed, .pending] ? [] : ["the steps read \(states)"]
        }

        // Assert
        #expect(report.findings.map(\.description) == [])
        #expect(report.boundaries.contains { $0.text.hasPrefix("step.afterWrite") })
    }
}

/// Two steps inserted and the first allowed, each write followed by a named point; the recovery inserts both again and
/// allows the first, as the agent's retried calls and its answer reading do.
private struct StepWrites: CrashScenario {
    /// The point after each write.
    var namedPoints: [String] { ["step.afterWrite"] }

    /// The whole state is the file under the root.
    var survivingState: CrashSurvivingState { .underTheRoot }

    /// Creates `agent.sqlite`.
    func seed(_ root: URL) async throws {
        _ = try await AgentStatusStore.open(FabricPaths(root: root), profile: .host).fileID()
    }

    /// Inserts both and allows the first.
    func operate(_ process: CrashProcess) async throws {
        let store = try await AgentStatusStore.open(FabricPaths(root: process.incarnation.root), profile: .host)
        _ = try await store.insertAccessStep(AccessStepStoreTests.row(1))
        try Self.reach(1)
        _ = try await store.insertAccessStep(AccessStepStoreTests.row(2))
        try Self.reach(2)
        _ = try await store.moveAccessStep(AccessStepStoreTests.row(1).id, from: [.pending], to: .allowed)
        try Self.reach(3)
    }

    /// Inserts both again, allows the first, and reads both states.
    func recover(_ process: CrashProcess) async throws -> [StepState] {
        let store = try await AgentStatusStore.open(FabricPaths(root: process.incarnation.root), profile: .host)
        _ = try await store.insertAccessStep(AccessStepStoreTests.row(1))
        _ = try await store.insertAccessStep(AccessStepStoreTests.row(2))
        _ = try await store.moveAccessStep(AccessStepStoreTests.row(1).id, from: [.pending], to: .allowed)
        var states: [StepState] = []
        for number: UInt8 in [1, 2] {
            if let row = try await store.accessStep(AccessStepStoreTests.row(number).id) {
                states.append(row.state)
            }
        }
        return states
    }

    /// The named point after write `index`.
    private static func reach(_ index: Int) throws {
        if CrashPoint("step.afterWrite", index: index).reach() == .fail {
            throw StepWriteFailure.injected
        }
    }
}

/// A failure the matrix injects.
private enum StepWriteFailure: Error {
    /// The named point failed.
    case injected
}

/// Writes one index row of a version 2 file.
private enum VersionTwoIndexRow: StoreStatement {
    /// Inserts the row.
    case insert

    /// Command, account, tool.
    typealias Bindings = Parameters<[UInt8], [UInt8], String>

    /// The SQL.
    var sql: StaticString { "INSERT INTO access_operation (operation_id, account_key, tool) VALUES (?, ?, ?)" }
    /// `agent`.
    var module: SchemaModuleID { .agentStatus }
}

/// The agent module as version 2 created it, before the step table.
private enum AgentModuleVersionTwo: SchemaModule {
    /// `agent`.
    static let id = SchemaModuleID.agentStatus
    /// Version 2.
    static let currentVersion = SchemaVersion.second
    /// Every build.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build.
    static let minWriterBuild = BuildFloor.anyBuild
    /// Version 2's tables: every table but those versions 3 and 4 add.
    static let creation = Array(AgentModule.creation.dropLast(AgentModule.versionThree.count + AgentModule.versionFour.count + AgentModule.versionFive.count + AgentModule.versionSix.count))
    /// Version 1 to 2, which a fresh version 2 file never runs.
    static let steps = [MigrationStep(from: .first, statements: [], followUp: .schemaOnly)]
}
