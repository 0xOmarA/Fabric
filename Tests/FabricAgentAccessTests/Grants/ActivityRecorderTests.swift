import FabricAgentAccess
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// Step 16's production recorder over `agent.sqlite` (agent access 11): one write per call, a listed row with its
/// targets sealed for its own seq, reads counted in one row per conversation and hour, and each write announced
/// through the activity signal.
@Suite(.scratchDirectory)
struct ActivityRecorderTests {
    /// The client.
    private static let client = AccessWorld.client
    /// The conversation.
    private static let room = AccessWorld.room

    /// A recorder into a fresh `agent.sqlite`, with the signal's recorded posts.
    private static func recorder(_ name: String) async throws -> RecorderWorld {
        let store = try await AgentStatusStore.open(FabricPaths(root: try TestScratch.newFolder(named: name)), profile: .host)
        let signals = CountingSignals()
        let signal = ActivitySignal(signals: signals, time: ManualTimeSource().timeSource)
        let recorder = AgentStoreActivity(
            store: store, sealing: OneKeySealing(), clock: FixedServerClock(now: ServerInstant(milliseconds: 1_728_000_000_000)), signal: signal)
        return RecorderWorld(store: store, recorder: recorder, signals: signals, signal: signal)
    }

    /// A call that acted on alice's account in the room, with `operation` when it started one.
    private static func activity(_ tool: ToolName, counting: ActivityCounting, outcome: ActivityOutcome, operation: CommandID? = nil) -> CallActivity {
        CallActivity(
            client: client, tool: tool, counting: counting, outcome: outcome,
            facts: AuditFacts(account: AccessWorld.aliceKey, conversation: room, operation: operation))
    }

    /// A listed call is one row with its account, tool, outcome, operation and homeserver time, and its detail opens
    /// only for its own seq; three reads of one room in one hour are one row counting 3; the first write is announced.
    @Test func eachCallIsOneWrite() async throws {
        // Arrange
        let world = try await Self.recorder("recorder")
        let operation = try CommandID(bytes: Array(repeating: 3, count: 16))
        let keys = AccessKeyring(account: AccessWorld.aliceKey, source: OneKeySealing())

        // Act
        await world.recorder.record(Self.activity("probe_converse", counting: .listed, outcome: .succeeded, operation: operation))
        for _ in 0..<3 {
            await world.recorder.record(Self.activity("no_arguments", counting: .counted, outcome: .counted))
        }
        let rows = try await world.store.activity(after: 0, limit: 10)
        let listed = try #require(rows.first)
        let detail = try keys.unseal(try #require(listed.detail), column: .activityDetail, rowKey: Array(String(listed.seq).utf8))

        // Assert
        #expect(rows.count == 2)
        #expect(listed.account == AccessWorld.aliceKey)
        #expect(listed.tool == "probe_converse")
        #expect(listed.outcome == .succeeded)
        #expect(listed.at == ServerInstant(milliseconds: 1_728_000_000_000))
        #expect(String(decoding: detail, as: UTF8.self).contains(Self.room.rawValue))
        #expect(throws: StoreFailure.self) { try keys.unseal(try #require(listed.detail), column: .activityDetail, rowKey: Array(String(listed.seq + 1).utf8)) }
        #expect(rows.last?.count == 3)
        #expect(rows.last?.tool == "no_arguments")
        #expect(world.signals.count == 1)
        await world.signal.stop()
    }

    /// Refusal counts of clients with no grant (4.4 step 2, 11): one write adds each count to its account-less row
    /// (client, tool and code, no account, no hour), dated on a registered account's homeserver clock, a later write
    /// adds to the same rows, a count below 1 writes nothing, and each write that wrote is announced.
    @Test func refusalCountsAddToTheirAccountlessRows() async throws {
        // Arrange
        let world = try await Self.recorder("refusals")
        let plain = RefusalCount(client: Self.client, tool: "no_arguments", code: "client_not_approved", count: 1)
        let named = RefusalCount(client: Self.client, tool: "name_length", code: "client_not_approved", count: 3)

        // Act
        await world.recorder.recordRefusals([plain, named])
        await world.recorder.recordRefusals([RefusalCount(client: Self.client, tool: "no_arguments", code: "client_not_approved", count: 4)])
        await world.recorder.recordRefusals([RefusalCount(client: Self.client, tool: "no_arguments", code: "client_not_approved", count: 0)])
        let rows = try await world.store.activity(after: 0, limit: 10)

        // Assert
        #expect(rows.map(\.tool) == ["no_arguments", "name_length"])
        #expect(rows.map(\.count) == [5, 3])
        #expect(rows.allSatisfy { $0.account == nil && $0.client == Self.client })
        #expect(rows.map(\.at) == [ServerInstant(milliseconds: 1_728_000_000_000), ServerInstant(milliseconds: 1_728_000_000_000)])
        #expect(rows.allSatisfy { $0.outcome == .refused(code: "client_not_approved") })
        #expect(try await world.store.activityCount(of: nil) == 2)
        #expect(world.signals.count == 1)
        await world.signal.stop()
    }
}

/// A recorder and what it writes into.
private struct RecorderWorld {
    /// `agent.sqlite`.
    let store: AgentStatusStore
    /// The recorder.
    let recorder: AgentStoreActivity
    /// The posted signals.
    let signals: CountingSignals
    /// The activity signal.
    let signal: ActivitySignal
}
