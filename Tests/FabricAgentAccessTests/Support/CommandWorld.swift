import CryptoKit
import FabricAccount
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricMCPRelay
import FabricRuntime
import FabricSearch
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
    /// The trace a test tool's body records into, set by the test around its call.
    @TaskLocal static var current: StepTrace?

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
        /// The statuses submitted commands of each kind take at once, as the account's owner importing them answers, in
        /// order, the last one for every later command; a kind not named stays `queued`.
        var imports: [CommandKindID: [KindStatus]] = [:]
        /// The commands submitted, in order.
        var submitted: [Command] = []
        /// The senders of events.
        var senders: [EventId: UserId] = [:]
        /// The change subscribers.
        var subscribers: [TrackedStream<Void>.Continuation] = []
        /// A failure every submission answers, when set.
        var submitFailure: CommandSubmitFailure?
        /// Waiters for a number of submissions or subscribers.
        var waiters: [CountWaiter] = []
        /// Whether `endWaits()` was called: every later wait returns at once.
        var waitsEnded = false
        /// How many of the next lookups read `.unknown` whatever the records hold, as a lookup that ran before another
        /// call's submission committed would.
        var hiddenLookups = 0
        /// A failure every lookup answers, when set.
        var lookupFailure: StoreFailure?
        /// The status a command takes once a withdrawal of it is submitted, as the owner's import leaves it: `cancelled`
        /// when the withdrawal removed it, another status when the owner imported it just before the withdrawal.
        var whenWithdrawn: (target: CommandID, status: KindStatus)?
    }

    /// One waiter for a count.
    private struct CountWaiter {
        /// What it counts.
        let counting: Counted
        /// The count it waits for.
        let count: Int
        /// Its continuation.
        let resume: CheckedContinuation<Void, Never>
    }

    /// What a waiter counts.
    private enum Counted {
        /// Submissions.
        case submissions
        /// Change subscribers.
        case subscribers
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
            if command.kind == WithdrawCommand.kind, let imported = state.whenWithdrawn,
                let target = state.records[imported.target]
            {
                state.records[imported.target] = OperationRecord(
                    command: target.command, kind: target.kind, origin: target.origin, payload: target.payload, status: imported.status)
            }
            Self.release(&state)
            state.records[command.id] = OperationRecord(
                command: command.id, kind: command.kind, origin: command.origin, payload: command.payload,
                status: Self.imported(command.kind, in: &state) ?? .queued)
            return .success(CommandReceipt(id: command.id, placement: .appended(InboxSequence(value: Int64(state.submitted.count)))))
        }
        notify()
        return try outcome.get()
    }

    /// The record of `id`; `.unknown` while lookups are hidden, the failure while lookups fail.
    func operation(_ id: CommandID) async throws(StoreFailure) -> OperationLookupResult {
        trace.record("lookup")
        let outcome: Result<OperationLookupResult, StoreFailure> = state.withLock { state in
            if let failure = state.lookupFailure {
                return .failure(failure)
            }
            if state.hiddenLookups > 0 {
                state.hiddenLookups -= 1
                return .success(.unknown)
            }
            return .success(state.records[id].map(OperationLookupResult.found) ?? .unknown)
        }
        return try outcome.get()
    }

    /// The sender the store knows.
    func sender(of event: EventId, in room: RoomId) async throws(StoreFailure) -> EventSender {
        trace.record("sender")
        return state.withLock { $0.senders[event] }.map(EventSender.user) ?? .unknown
    }

    /// A wakeup per change, newest kept.
    func changes() -> TrackedStream<Void> {
        let pair = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        state.withLock { state in
            state.subscribers.append(pair.continuation)
            Self.release(&state)
        }
        return pair.stream
    }

    /// Returns once `count` commands were submitted.
    func submissions(atLeast count: Int) async {
        await waitFor(.submissions, count)
    }

    /// Returns once `count` change subscriptions were made.
    func subscribers(atLeast count: Int) async {
        await waitFor(.subscribers, count)
    }

    /// Resumes every waiter whatever its count, once the call it waits on has ended, so a test whose call never
    /// submits fails on its expectations instead of waiting for ever.
    func endWaits() {
        let waiters = state.withLock { state -> [CountWaiter] in
            defer {
                state.waiters = []
                state.waitsEnded = true
            }
            return state.waiters
        }
        for waiter in waiters {
            waiter.resume.resume()
        }
    }

    /// Waits until the counted value reaches `count`.
    private func waitFor(_ counting: Counted, _ count: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = state.withLock { state -> Bool in
                guard Self.value(counting, in: state) < count, !state.waitsEnded else {
                    return true
                }
                state.waiters.append(CountWaiter(counting: counting, count: count, resume: continuation))
                return false
            }
            if ready {
                continuation.resume()
            }
        }
    }

    /// The counted value now.
    private static func value(_ counting: Counted, in state: State) -> Int {
        switch counting {
        case .submissions: state.submitted.count
        case .subscribers: state.subscribers.count
        }
    }

    /// Resumes the waiters whose count is reached.
    private static func release(_ state: inout State) {
        let snapshot = state
        let ready = state.waiters.filter { value($0.counting, in: snapshot) >= $0.count }
        state.waiters.removeAll { value($0.counting, in: snapshot) >= $0.count }
        for waiter in ready {
            waiter.resume.resume()
        }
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

    /// Makes every command of `kind` submitted from now on read `status` at once, as the owner's import of it would
    /// answer (a cancel the owner imported, or one its import declined).
    func importSubmissions(of kind: CommandKindID, as status: KindStatus) {
        importSubmissions(of: kind, as: [status])
    }

    /// Makes `target` read `status` once a withdrawal is submitted, as the owner's import leaves it: `cancelled` when the
    /// withdrawal removed it, another status when the owner imported it just before the withdrawal reached the inbox,
    /// which then removes nothing.
    func whenWithdrawn(_ target: CommandID, reads status: KindStatus) {
        state.withLock { $0.whenWithdrawn = (target, status) }
    }

    /// Makes the commands of `kind` submitted from now on read `statuses` at once, in order, the last for every later one.
    func importSubmissions(of kind: CommandKindID, as statuses: [KindStatus]) {
        state.withLock { $0.imports[kind] = statuses }
    }

    /// The status the next submitted command of `kind` takes, consuming it unless it is the last.
    private static func imported(_ kind: CommandKindID, in state: inout State) -> KindStatus? {
        guard var statuses = state.imports[kind], let first = statuses.first else {
            return nil
        }
        if statuses.count > 1 {
            statuses.removeFirst()
            state.imports[kind] = statuses
        }
        return first
    }

    /// Makes the store know `sender` sent `event`.
    func setSender(_ sender: UserId, of event: EventId) {
        state.withLock { $0.senders[event] = sender }
    }

    /// Forgets the inbox's record of `id`, as intent retention does once its days have passed.
    func forget(_ id: CommandID) {
        state.withLock { $0.records[id] = nil }
    }

    /// Makes the next `count` lookups read `.unknown`, as if another call's submission of the same name committed just
    /// after each of them read.
    func hideLookups(_ count: Int) {
        state.withLock { $0.hiddenLookups = count }
    }

    /// Makes every lookup fail with `failure`, as an account whose store cannot be read.
    func failLookups(with failure: StoreFailure) {
        state.withLock { $0.lookupFailure = failure }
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
        AccountAccessKeys(derivingFrom: SecretBytes(Array(account.rawValue.utf8.prefix(32))), store: Self.store)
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

/// The framework tests' tools read no store: a body or outcome that asks for a read model is a broken fixture.
struct NoStoreReads: AccountReadSource {
    /// No scope.
    func scope(under grant: AccessGrant) async throws(ToolError) -> AccountReadScope {
        throw .internalFault(FaultReference.logged("a framework test's tool read a store"))
    }

    /// No room.
    func visibleRoom(_ reference: ConversationRef, in memberships: Set<FabricAgentAccess.OwnMembership>, under grant: AccessGrant) async throws(ToolError) -> VisibleRoom {
        throw .conversationNotFound
    }

    /// No event.
    func visibleRoom(ofEvent event: EventId, under grant: AccessGrant) async throws(ToolError) -> VisibleRoom {
        throw .eventNotFound
    }

    /// No server.
    func directory(under grant: AccessGrant) async throws(ToolError) -> DirectoryReads {
        throw .internalFault(FaultReference.logged("a framework test's tool read a directory"))
    }

    /// An account the registry does not hold.
    func standing(under grant: AccessGrant) async -> AccountStanding? {
        nil
    }

    /// No alias.
    func resolve(_ alias: RoomAlias, under grant: AccessGrant) async throws(ToolError) -> ResolvedAlias {
        throw .conversationNotFound
    }

    /// No profile.
    func profile(of person: UserId, under grant: AccessGrant) async throws(ToolError) -> ProfileLookup {
        .notFound
    }

    /// Every account has its owner.
    func awaitsOwner(under grant: AccessGrant) async -> Bool {
        false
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
    /// The Fabric-side steps' doubles.
    let steps: StepDoubles
    /// Step 11's doubles.
    let files: FileDoubles
    /// The confirmations of this world's agent start.
    let confirmations: ConfirmationLedger
    /// The daily quotas.
    let quotas = MemoryQuotas()
    /// The request rows step 2 records.
    let requests = RecordingRequests()
    /// The activity rows step 16 records.
    let calls = RecordingCallActivity()
    /// The step notices the gateway posted.
    let notices = RecordedNotices()
    /// Step 2's unapproved half.
    let unapproved: UnapprovedCalls

    /// What bodies read through `AccountReads`: nothing by default (a framework test's tool reads no store).
    let reads: any AccountReadSource

    /// A world on `time` whose bodies read through `reads`.
    init(time: ManualTimeSource = ManualTimeSource(), reads: any AccountReadSource = NoStoreReads()) {
        self.time = time
        self.reads = reads
        alice = MemoryOperations(trace: trace)
        aliceWork = MemoryOperations(trace: trace)
        bob = MemoryOperations(trace: trace)
        index = MemoryIndex(trace: trace)
        limiter = AccessRateLimiter(time: time.timeSource)
        demand = AccessDemand(time: time.timeSource, operations: MemoryDemandOperations(), sink: demandSink)
        steps = StepDoubles(trace: trace, time: time.timeSource)
        files = FileDoubles(trace: trace)
        confirmations = ConfirmationLedger(epoch: AgentStartEpoch(time: time.timeSource), time: time.timeSource)
        unapproved = UnapprovedCalls(time: time.timeSource, sink: requests)
    }

    /// The gateway over the world's doubles.
    var gateway: CommandGateway {
        CommandGateway(
            operations: MemoryOperationsSource(accounts: [AccessWorld.aliceKey: alice, AccessWorld.aliceWorkKey: aliceWork, AccessWorld.bobKey: bob]),
            index: index, keys: FixedKeys(), limiter: limiter, time: time.timeSource, cancels: .production, steps: steps.services, quotas: quotas,
            reads: reads, notices: notices)
    }

    /// A server over `catalog` with `standings` by principal name, the given facts (traced), and the world's services.
    func server(_ catalog: AccessCatalog, standings: [String: ClientStanding], facts: FixedFacts) -> AccessServer {
        server(catalog, standings: standings, facts: facts, confirmations: confirmations)
    }

    /// A server as `server(_:standings:facts:)` makes it, with the confirmations of `confirmations`' agent start (a
    /// second ledger stands for an agent restart) and step 11's services `files`, the world's doubles when `nil`.
    func server(
        _ catalog: AccessCatalog, standings: [String: ClientStanding], facts: FixedFacts, confirmations: ConfirmationLedger, files: FileServices? = nil
    ) -> AccessServer {
        server(catalog, grants: FixedGrants(standings: standings), facts: facts, confirmations: confirmations, files: files)
    }

    /// A server as above over `grants`, reading events through `events` (a hub over an empty journal when `nil`) and
    /// device preferences from `device` (none open when `nil`), its list methods paging at `listPageSize`.
    func server(
        _ catalog: AccessCatalog, grants: any GrantDirectory, facts: FixedFacts, confirmations: ConfirmationLedger? = nil, files: FileServices? = nil,
        events: EventHub? = nil, device: DeviceReads? = nil, listPageSize: ListPageSize = .standard
    ) -> AccessServer {
        AccessServer(
            catalog: catalog, grants: grants, facts: TracingFacts(facts: facts, trace: trace), limiter: limiter,
            info: ServerInfo(name: "fabric", title: "Fabric", version: "test"), commands: gateway, activity: RecordingActivity(trace: trace),
            demand: demand, confirmations: confirmations ?? self.confirmations, files: files ?? self.files.services,
            records: AccessRecords(unapproved: unapproved, activity: calls), events: events ?? hub(catalog, journal: MemoryJournal()),
            device: device ?? DeviceReads(source: NoDevicePreferences()), listPageSize: listPageSize)
    }

    /// Stops the demand's tasks.
    func finish() async {
        await demand.stop()
    }
}

/// No device preferences are open: a body that reads one meets the store's failure.
struct NoDevicePreferences: DevicePreferenceSource {
    /// Always fails, as an unreadable `registry.sqlite` does.
    func preferences() async throws(StoreFailure) -> DevicePreferences {
        throw .io(code: 14)
    }
}

extension CallOutcome {
    /// The structured content of a successful body, or `nil`.
    var structured: JSONValue? {
        guard let body, body.status == .success else {
            return nil
        }
        return body.structured
    }

    /// The structured content's member at `keys`, or `nil`.
    func value(at keys: String...) -> JSONValue? {
        var current = structured
        for key in keys {
            guard case .object(let object)? = current else {
                return nil
            }
            current = object[JSONKey(key)]
        }
        return current
    }

    /// The report's `operation` handle text, or `nil`.
    var handle: String? {
        guard case .string(let text)? = value(at: "operation") else {
            return nil
        }
        return text
    }

    /// The report's `state`, or `nil`.
    var state: String? {
        guard case .string(let text)? = value(at: "state") else {
            return nil
        }
        return text
    }
}

extension AccessWorld {
    /// Alice's first account under Read and Send, every class consented.
    static let sender = approved([grant(alice, key: aliceKey, scope: .readAndSend)])

    /// A modern `tools/call` of `name` with the JSON object `arguments`, carried by line `line`.
    static func call(_ name: String, _ arguments: String, line: UInt64) throws -> ToolCall {
        let document = try JSONDocument.parse(Array(arguments.utf8))
        return ToolCall(
            name: name, arguments: document.root, peer: RequestPeer(era: .modern, capabilities: .none, declaredClient: nil),
            line: LineSequence(line), inputResponses: [:], requestState: nil, progress: nil)
    }

    /// Facts with alice a member of a v1.16 server and joined to the design room, for the gated test tools.
    static func joinedFacts() throws -> FixedFacts {
        FixedFacts(accounts: [aliceKey: member()], rooms: [room: try joined(levels: #"{"users":{"@alice:example.org":100}}"#)])
    }
}
