@testable import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Synchronization
import Testing

/// The activity log never says Done before an operation is done, and records each ask and its answer (agent access 11,
/// 4.7): a call whose operation waits for the user's approval is listed "Waiting for your approval", one whose
/// operation is queued "In progress"; the settler then sets the row to how the operation ended and appends the user's
/// answer once, at the time it learned of it, naming the same app, action and conversation.
@Suite(.scratchDirectory)
struct ActivitySettlerTests {
    /// The operation the rows name.
    private static let operation = try! CommandID(bytes: Array(repeating: 4, count: 16))

    /// A call answered with each report state and approval is recorded as the matching outcome: waiting for approval is
    /// asked, queued is in progress, a refusal and a lapse say so, a plain cancel is cancelled.
    @Test func callOutcomesFollowTheirReports() {
        // Arrange
        let reports: [(JSONObject, ActivityOutcome)] = [
            (["state": "waiting", "approval": ["state": "waiting_for_approval"]], .asked),
            (["state": "queued"], .inProgress),
            (["state": "running"], .inProgress),
            (["state": "succeeded"], .succeeded),
            (["state": "cancelled", "approval": ["state": "refused_by_user"]], .notDone(.refused)),
            (["state": "cancelled", "approval": ["state": "approval_timed_out"]], .notDone(.timedOut)),
            (["state": "cancelled"], .cancelled),
            (["state": "failed", "failure": ["code": "server_refused"]], .failed(code: "server_refused")),
        ]

        // Act
        let read = reports.map { ActivityOutcomes.reported($0.0) }

        // Assert
        #expect(read == reports.map { $0.1 })
    }

    /// An ask the user allows: the row waits for approval, then, once allowed and queued, reads in progress with one
    /// "Allowed by you" entry naming the same tool and conversation, and once sent reads Done; a further pass adds
    /// nothing.
    @Test func allowedAskIsRecordedOnceAndItsRowEndsDone() async throws {
        // Arrange
        let world = try await SettlerWorld.make("allowed")
        try await world.append(.asked)
        world.operations.set(.found(Self.record(.waiting(.forYouInFabric), approval: .waiting(until: ServerInstant(milliseconds: 9)))))
        await world.settler.load()
        let waiting = try await world.outcomes()

        // Act
        world.operations.set(.found(Self.record(.queued, approval: nil)))
        await world.settler.settleAll()
        let allowed = try await world.outcomes()
        world.operations.set(.found(Self.record(.succeeded(RegisteredSuccess(kind: Self.kind, success: ProbeSuccess(label: "probe"))), approval: nil)))
        await world.settler.settleAll()
        await world.settler.settleAll()
        let rows = try await world.store.activity(after: 0, limit: 10)
        let answer = try #require(rows.last)
        let detail = try world.keys.unseal(try #require(answer.detail), column: .activityDetail, rowKey: Array(String(answer.seq).utf8))

        // Assert
        #expect(waiting == [.asked])
        #expect(allowed == [.inProgress, .answer(allowed: true)])
        #expect(rows.map(\.outcome) == [.succeeded, .answer(allowed: true)])
        #expect(answer.tool == "rename_conversation")
        #expect(answer.at == ServerInstant(milliseconds: 1_728_000_000_000))
        #expect(String(decoding: detail, as: UTF8.self).contains(AccessWorld.room.rawValue))
        #expect(await world.settler.openCount == 0)
        await world.finish()
    }

    /// An ask the user refuses: the row reads "Not done: you refused it" and one "Refused by you" entry follows; a lapse
    /// reads "Not done: not answered in time" with no answer entry.
    @Test(arguments: [true, false])
    func refusedOrLapsedAskIsNotDone(refused: Bool) async throws {
        // Arrange
        let world = try await SettlerWorld.make(refused ? "refused" : "lapsed")
        try await world.append(.asked)
        world.operations.set(
            .found(Self.record(.cancelled, approval: refused ? .refused : .timedOut(at: ServerInstant(milliseconds: 9)))))

        // Act
        await world.settler.load()
        await world.settler.settleAll()
        let outcomes = try await world.outcomes()

        // Assert
        #expect(outcomes == (refused ? [.notDone(.refused), .answer(allowed: false)] : [.notDone(.timedOut)]))
        await world.finish()
    }

    /// A send queued while the server cannot be reached is "In progress", never Done, until the operation succeeds.
    @Test func queuedSendIsInProgressUntilSent() async throws {
        // Arrange
        let world = try await SettlerWorld.make("queued")
        try await world.append(.inProgress)
        world.operations.set(.found(Self.record(.queued, approval: nil)))
        await world.settler.load()
        let queued = try await world.outcomes()

        // Act
        world.operations.set(.found(Self.record(.succeeded(RegisteredSuccess(kind: Self.kind, success: ProbeSuccess(label: "probe"))), approval: nil)))
        await world.settler.settleAll()
        let sent = try await world.outcomes()

        // Assert
        #expect(queued == [.inProgress])
        #expect(sent == [.succeeded])
        await world.finish()
    }

    /// The kind the records name.
    private static let kind = CommandKindID("sync.setState")

    /// A record of the operation in `status` with `approval`.
    private static func record(_ status: KindStatus, approval: StepApproval?) -> OperationRecord {
        OperationRecord(
            command: operation, kind: kind,
            origin: .agentAccess(AgentAccessOrigin(client: AccessWorld.client, tool: try! CommandTag("rename_conversation"), arguments: try! ArgumentDigest(bytes: Array(repeating: 0, count: 32)))),
            payload: nil, status: status, approval: approval)
    }
}

/// A settler over a fresh `agent.sqlite` and scripted operations.
private struct SettlerWorld {
    /// The store.
    let store: AgentStatusStore
    /// The scripted operations.
    let operations: ScriptedOperations
    /// The settler.
    let settler: ActivitySettler
    /// The signal it announces through.
    let signal: ActivitySignal
    /// The account's keys.
    let keys: AccessKeyring

    /// A world in a fresh folder.
    static func make(_ name: String) async throws -> SettlerWorld {
        let store = try await AgentStatusStore.open(FabricPaths(root: try TestScratch.newFolder(named: name)), profile: .host)
        let time = ManualTimeSource().timeSource
        let signal = ActivitySignal(signals: CountingSignals(), time: time)
        let operations = ScriptedOperations()
        let settler = ActivitySettler(
            store: store, operations: operations, changes: { _ in
                let pair = TrackedStream.makeStream(of: Void.self)
                pair.continuation.finish()
                return pair.stream
            }, sealing: OneKeySealing(),
            clock: FixedServerClock(now: ServerInstant(milliseconds: 1_728_000_000_000)), signal: signal, time: time)
        return SettlerWorld(
            store: store, operations: operations, settler: settler, signal: signal, keys: AccessKeyring(account: AccessWorld.aliceKey, source: OneKeySealing()))
    }

    /// Appends the call's row, holding `outcome`, with its sealed conversation.
    func append(_ outcome: ActivityOutcome) async throws {
        let recorder = AgentStoreActivity(
            store: store, sealing: OneKeySealing(), clock: FixedServerClock(now: ServerInstant(milliseconds: 1_727_000_000_000)), signal: signal)
        await recorder.record(
            CallActivity(
                client: AccessWorld.client, tool: "rename_conversation", counting: .listed, outcome: outcome,
                facts: AuditFacts(account: AccessWorld.aliceKey, conversation: AccessWorld.room, operation: ActivitySettlerTests.operationForWorld)))
    }

    /// Every row's outcome, oldest first.
    func outcomes() async throws -> [ActivityOutcome?] {
        try await store.activity(after: 0, limit: 10).map(\.outcome)
    }

    /// Stops the signal.
    func finish() async {
        await settler.stop()
        await signal.stop()
    }
}

extension ActivitySettlerTests {
    /// The operation, for the world.
    fileprivate static var operationForWorld: CommandID { operation }
}

/// Operations whose record a test sets.
private final class ScriptedOperations: ActivityOperations {
    /// The reading every lookup answers.
    private let reading = Mutex<ActivityOperationReading>(.gone)

    /// Sets the reading.
    func set(_ next: ActivityOperationReading) {
        reading.withLock { $0 = next }
    }

    /// The reading set last.
    func reading(of command: CommandID, on account: AccountKey, client: ClientKey) async -> ActivityOperationReading {
        reading.withLock { $0 }
    }
}
