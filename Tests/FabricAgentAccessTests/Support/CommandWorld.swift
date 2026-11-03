import CryptoKit
import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// What the framework did, in order, as the recording doubles saw it: the facts it read, the assertion it began, the
/// bodies that ran, the index rows it wrote, the commands it submitted and the operations it looked up. AA-T10 reads
/// it to check that the steps run in order and that a refusal leaves every later step unrun.
final class StepTrace: Sendable {
    /// The entries so far.
    private let entries = Mutex<[String]>([])

    /// Appends one entry.
    func record(_ entry: String) {
        entries.withLock { $0.append(entry) }
    }

    /// Every entry, in order.
    var all: [String] {
        entries.withLock { $0 }
    }

    /// The entries that start with `prefix`.
    func entries(startingWith prefix: String) -> [String] {
        all.filter { $0.hasPrefix(prefix) }
    }
}

/// One account's command side in memory: the commands submitted, each command's record, the senders the store knows
/// and the change wakeups, so a test sets a status and the gateway's follow-up sees it as a commit.
final class MemoryOperations: AccountOperations {
    /// The state behind one lock.
    private struct State {
        /// The records by command.
        var records: [CommandID: OperationRecord] = [:]
        /// The commands submitted, in order.
        var submitted: [Command] = []
        /// The senders of events.
        var senders: [EventId: UserId] = [:]
        /// The change subscribers.
        var subscribers: [TrackedStream<Void>.Continuation] = []
        /// A failure every submission answers, when set.
        var submitFailure: CommandSubmitFailure?
    }

    /// The trace.
    private let trace: StepTrace
    /// The state.
    private let state = Mutex(State())

    /// Operations recording into `trace`.
    init(trace: StepTrace) {
        self.trace = trace
    }

    /// The commands submitted, in order.
    var submitted: [Command] {
        state.withLock { $0.submitted }
    }

    /// Records the command at the inbox commit: `queued`, or `alreadyPresent` for a command ID already there.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt {
        trace.record("submit \(command.kind.rawValue)")
        let outcome: Result<CommandReceipt, CommandSubmitFailure> = state.withLock { state in
            if let failure = state.submitFailure {
                return .failure(failure)
            }
            guard state.records[command.id] == nil else {
                return .success(CommandReceipt(id: command.id, placement: .alreadyPresent))
            }
            state.submitted.append(command)
            state.records[command.id] = OperationRecord(
                command: command.id, kind: command.kind, origin: command.origin, payload: command.payload, status: .queued)
            return .success(CommandReceipt(id: command.id, placement: .appended(InboxSequence(value: Int64(state.submitted.count)))))
        }
        notify()
        return try outcome.get()
    }

    /// The record of `id`.
    func operation(_ id: CommandID) async throws(StoreFailure) -> OperationLookupResult {
        trace.record("lookup")
        return state.withLock { $0.records[id] }.map(OperationLookupResult.found) ?? .unknown
    }

    /// The sender the store knows.
    func sender(of event: EventId, in room: RoomId) async throws(StoreFailure) -> EventSender {
        trace.record("sender")
        return state.withLock { $0.senders[event] }.map(EventSender.user) ?? .unknown
    }

    /// A wakeup per change, newest kept.
    func changes() -> TrackedStream<Void> {
        let pair = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        state.withLock { $0.subscribers.append(pair.continuation) }
        return pair.stream
    }

    /// Moves `id` to `status`, as a commit would, and wakes the subscribers.
    func set(_ id: CommandID, status: KindStatus) {
        state.withLock { state in
            guard let record = state.records[id] else {
                return
            }
            state.records[id] = OperationRecord(command: id, kind: record.kind, origin: record.origin, payload: record.payload, status: status)
        }
        notify()
    }

    /// Puts a record in place, as another client's command would be.
    func insert(_ record: OperationRecord) {
        state.withLock { $0.records[record.command] = record }
    }

    /// Makes the store know `sender` sent `event`.
    func setSender(_ sender: UserId, of event: EventId) {
        state.withLock { $0.senders[event] = sender }
    }

    /// Makes every submission fail with `failure`.
    func failSubmissions(with failure: CommandSubmitFailure) {
        state.withLock { $0.submitFailure = failure }
    }

    /// Wakes every subscriber.
    private func notify() {
        for subscriber in state.withLock({ $0.subscribers }) {
            _ = subscriber.yield(())
        }
    }
}

/// The command sides of the test accounts.
struct MemoryOperationsSource: OperationsSource {
    /// The command side of each account.
    let accounts: [AccountKey: MemoryOperations]

    /// The account's command side; an account the test did not give is not found.
    func operations(for account: AccountKey) async throws(ToolError) -> any AccountOperations {
        guard let operations = accounts[account] else {
            throw .accountNotFound
        }
        return operations
    }
}

/// The operation index in memory.
actor MemoryIndex: OperationIndex {
    /// The trace.
    private let trace: StepTrace
    /// The entries by command.
    private(set) var entries: [CommandID: AccessOperationEntry] = [:]

    /// An index recording into `trace`.
    init(trace: StepTrace) {
        self.trace = trace
    }

    /// Records `entry`, keeping a command's first entry.
    func record(_ entry: AccessOperationEntry) async throws(StoreFailure) {
        trace.record("index \(entry.tool.rawValue)")
        if entries[entry.command] == nil {
            entries[entry.command] = entry
        }
    }

    /// The entry of `command`.
    func entry(of command: CommandID) async throws(StoreFailure) -> AccessOperationEntry? {
        entries[command]
    }

    /// Forgets every entry, as a recreated `agent.sqlite` would.
    func clear() {
        entries = [:]
    }
}

/// Keys derived from a fixed key per account, so tokens and command identities are the same on every run.
struct FixedKeys: AccessKeySource {
    /// The keys of `account`: HKDF from bytes that depend on the account, and a fixed store identity.
    func keys(for account: AccountKey) async throws(ToolError) -> AccountAccessKeys {
        AccountAccessKeys(derivingFrom: SymmetricKey(data: Array(account.rawValue.utf8.prefix(32))), store: Self.store)
    }

    /// The store identity of every test account.
    static let store = try! StoreID(bytes: Array(repeating: 5, count: 16))
}

/// Activity assertions that record their begins and ends in the trace.
struct RecordingActivity: ActivityAssertions {
    /// The trace.
    let trace: StepTrace

    /// Records the begin.
    func begin(_ work: AssertedWork) -> any HeldActivity {
        trace.record("begin \(work)")
        return RecordedHold(trace: trace, work: work)
    }
}

/// One recorded assertion.
private struct RecordedHold: HeldActivity {
    /// The trace.
    let trace: StepTrace
    /// The work.
    let work: AssertedWork

    /// Records the end.
    func end() {
        trace.record("end \(work)")
    }
}

/// Gate facts that record each read in the trace before answering from `FixedFacts`.
struct TracingFacts: AccountFactsSource {
    /// The facts.
    let facts: FixedFacts
    /// The trace.
    let trace: StepTrace

    /// Records the read and answers.
    func capabilities(of grant: AccessGrant) async throws(ToolError) -> AccountCapabilities {
        trace.record("facts \(grant.user.rawValue)")
        return try await facts.capabilities(of: grant)
    }

    /// Records the read and answers.
    func room(_ reference: ConversationRef, under grant: AccessGrant) async throws(ToolError) -> GatedRoom {
        trace.record("room")
        return try await facts.room(reference, under: grant)
    }
}

/// The demanded sets published, in order.
final class RecordingDemandSink: AccessDemandSink {
    /// The sets.
    private let sets = Mutex<[Set<AccountKey>]>([])

    /// Records a set.
    func publish(_ demanded: Set<AccountKey>) async {
        sets.withLock { $0.append(demanded) }
    }

    /// The sets published.
    var published: [Set<AccountKey>] {
        sets.withLock { $0 }
    }
}

/// An operation rule source in memory: statuses per account and a change wakeup per account.
final class MemoryDemandOperations: DemandOperationsSource {
    /// The statuses per account.
    private let statuses = Mutex<[AccountKey: [KindStatus]]>([:])
    /// The subscribers per account.
    private let subscribers = Mutex<[AccountKey: [TrackedStream<Void>.Continuation]]>([:])
    /// Reads per account.
    private let reads = Mutex<[AccountKey: Int]>([:])

    /// The statuses of `account`.
    func statuses(of account: AccountKey) async throws(StoreFailure) -> [KindStatus] {
        reads.withLock { $0[account, default: 0] += 1 }
        return statuses.withLock { $0[account] ?? [] }
    }

    /// A wakeup per change of `account`.
    func changes(of account: AccountKey) -> TrackedStream<Void> {
        let pair = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        subscribers.withLock { $0[account, default: []].append(pair.continuation) }
        return pair.stream
    }

    /// Sets `account`'s statuses as a commit would, waking its watchers.
    func set(_ account: AccountKey, _ values: [KindStatus]) {
        statuses.withLock { $0[account] = values }
        for subscriber in subscribers.withLock({ $0[account] ?? [] }) {
            _ = subscriber.yield(())
        }
    }

    /// How many times `account`'s statuses were read.
    func readCount(of account: AccountKey) -> Int {
        reads.withLock { $0[account] ?? 0 }
    }
}

/// The command-side world of the framework tests: a manual clock, the recording doubles, one command side per test
/// account and the services a server is composed with.
struct CommandWorld {
    /// The clock.
    let time: ManualTimeSource
    /// The trace.
    let trace = StepTrace()
    /// Alice's first account's command side.
    let alice: MemoryOperations
    /// Alice's second account's command side.
    let aliceWork: MemoryOperations
    /// Bob's account's command side.
    let bob: MemoryOperations
    /// The index.
    let index: MemoryIndex
    /// The limiter.
    let limiter: AccessRateLimiter
    /// The demand.
    let demand: AccessDemand
    /// The demanded sets published.
    let demandSink = RecordingDemandSink()

    /// A world on `time`.
    init(time: ManualTimeSource = ManualTimeSource()) {
        self.time = time
        alice = MemoryOperations(trace: trace)
        aliceWork = MemoryOperations(trace: trace)
        bob = MemoryOperations(trace: trace)
        index = MemoryIndex(trace: trace)
        limiter = AccessRateLimiter(time: time.timeSource)
        demand = AccessDemand(time: time.timeSource, operations: MemoryDemandOperations(), sink: demandSink)
    }

    /// The gateway over the world's doubles.
    var gateway: CommandGateway {
        CommandGateway(
            operations: MemoryOperationsSource(accounts: [AccessWorld.aliceKey: alice, AccessWorld.aliceWorkKey: aliceWork, AccessWorld.bobKey: bob]),
            index: index, keys: FixedKeys(), limiter: limiter, time: time.timeSource, cancels: .production)
    }

    /// A server over `catalog` with `standings` by principal name, the given facts (traced), and the world's services.
    func server(_ catalog: AccessCatalog, standings: [String: ClientStanding], facts: FixedFacts) -> AccessServer {
        AccessServer(
            catalog: catalog, grants: FixedGrants(standings: standings), facts: TracingFacts(facts: facts, trace: trace), limiter: limiter,
            info: ServerInfo(name: "fabric", title: "Fabric", version: "test"), commands: gateway, activity: RecordingActivity(trace: trace),
            demand: demand)
    }

    /// Stops the demand's tasks.
    func finish() async {
        await demand.stop()
    }
}
