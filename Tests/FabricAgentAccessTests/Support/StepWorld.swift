import FabricAgentAccess
import FabricCore
import FabricMCP
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricWork
import Foundation
import Synchronization

/// The `access_step` rows in memory, with the trace of their writes, so a test reads what the gateway stored and moved.
actor MemoryStepStore: StepStore {
    private let trace: StepTrace
    /// The rows by step id, in insertion order.
    private var rows: [StepID: AccessStepRow] = [:]
    /// The insertion order.
    private var order: [StepID] = []

    /// A store recording into `trace`.
    init(trace: StepTrace) {
        self.trace = trace
    }

    /// Inserts `row` unless its id exists.
    func insertStep(_ row: AccessStepRow) async throws(StoreFailure) -> AccessStepRow {
        trace.record("step \(row.kind.rawValue)")
        if let existing = rows[row.id] {
            return existing
        }
        rows[row.id] = row
        order.append(row.id)
        return row
    }

    func step(_ id: StepID) async throws(StoreFailure) -> AccessStepRow? {
        rows[id]
    }

    func step(command: CommandID) async throws(StoreFailure) -> AccessStepRow? {
        rows.values.first { $0.command == command }
    }

    func openStep(client: ClientKey, account: AccountKey, tool: CommandTag, arguments: ArgumentDigest) async throws(StoreFailure) -> AccessStepRow? {
        order.compactMap { rows[$0] }.first {
            $0.client == client && $0.account == account && $0.tool == tool && $0.arguments == arguments && $0.state.isOpen
        }
    }

    /// Every open row.
    func openSteps() async throws(StoreFailure) -> [AccessStepRow] {
        order.compactMap { rows[$0] }.filter(\.state.isOpen)
    }

    /// Compare-and-set of the state.
    func moveStep(_ id: StepID, from: Set<StepState>, to state: StepState) async throws(StoreFailure) -> Bool {
        guard let row = rows[id], from.contains(row.state) else {
            return false
        }
        trace.record("move \(state)")
        rows[id] = AccessStepRow(
            id: row.id, client: row.client, account: row.account, kind: row.kind, tool: row.tool, arguments: row.arguments, command: row.command,
            state: state, body: row.body, expiresAt: row.expiresAt)
        return true
    }

    /// Every row, in insertion order.
    var all: [AccessStepRow] {
        order.compactMap { rows[$0] }
    }

    /// Deletes the row of `id`, as a trim, a recreated `agent.sqlite` or a change to the file would.
    func remove(_ id: StepID) {
        rows[id] = nil
        order.removeAll { $0 == id }
    }
}

/// The user's step answers in memory, with a change wakeup per answer. Each answer covers the terms of the row it was
/// given for, as the app's MAC does, so it never answers another row stored later under the same step id.
final class MemoryStepAnswers: StepAnswerReading {
    /// The answers by the terms they cover.
    private let answers = Mutex<[StepAnswerTerms: StepAnswer]>([:])
    private let subscribers = Mutex<[TrackedStream<Void>.Continuation]>([])

    /// The answer to the row `terms` describe.
    func answer(to terms: StepAnswerTerms) async throws(StoreFailure) -> StepAnswer? {
        answers.withLock { $0[terms] }
    }

    /// A wakeup per answer, newest kept.
    func changes() -> TrackedStream<Void> {
        let pair = TrackedStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        subscribers.withLock { $0.append(pair.continuation) }
        return pair.stream
    }

    /// Records `answer` to `row`, as the app's verified `access_control` row would, and wakes the subscribers.
    func answer(_ row: AccessStepRow, _ answer: StepAnswer) {
        answers.withLock { $0[StepAnswerTerms(row: row)] = answer }
        for subscriber in subscribers.withLock({ $0 }) {
            _ = subscriber.yield(())
        }
    }

    /// How many change subscriptions were made.
    var subscriberCount: Int {
        subscribers.withLock { $0.count }
    }
}

/// Grants as the allow check reads them, set by the test per client and account; rooms are visible unless hidden.
final class MemoryStepGrants: StepGrantReading {
    /// The lookups by client and account.
    private let grants = Mutex<[String: StepGrantLookup]>([:])
    /// The hidden rooms.
    private let hidden = Mutex<Set<RoomId>>([])

    /// The lookup of `client` on `account`, `notGranted` when the test set none.
    func grant(of client: ClientKey, on account: AccountKey) async -> StepGrantLookup {
        grants.withLock { $0[Self.key(client, account)] } ?? .notGranted
    }

    func roomVisible(_ room: RoomId, to client: ClientKey, on account: AccountKey) async -> Bool {
        !hidden.withLock { $0.contains(room) }
    }

    /// Sets the lookup of `client` on `account`.
    func set(_ lookup: StepGrantLookup, client: ClientKey, account: AccountKey) {
        grants.withLock { $0[Self.key(client, account)] = lookup }
    }

    /// Grants `grant` as the allow check reads it.
    func grant(_ grant: AccessGrant) {
        set(
            .granted(StepGrantView(scope: grant.scope, consentedClasses: grant.consentedClasses, generation: grant.generation)), client: grant.client,
            account: grant.account)
    }

    /// Hides `room` from every grant.
    func hide(_ room: RoomId) {
        hidden.withLock { _ = $0.insert(room) }
    }

    /// The dictionary key.
    private static func key(_ client: ClientKey, _ account: AccountKey) -> String {
        "\(client.hex)|\(account.rawValue)"
    }
}

/// A homeserver clock the test sets.
final class SetServerClock: AccessServerClock {
    private let reading = Mutex<Knowledge<ServerInstant>>(.known(ServerInstant(milliseconds: 1_800_000_000_000)))

    /// The reading for every account.
    func now(on account: AccountKey) -> Knowledge<ServerInstant> {
        reading.withLock { $0 }
    }

    /// Moves the clock to `instant`.
    func set(_ instant: Knowledge<ServerInstant>) {
        reading.withLock { $0 = instant }
    }

    /// Moves the clock on by `duration`.
    func advance(by duration: Duration) {
        reading.withLock { reading in
            if case .known(let now) = reading {
                reading = .known(now.advanced(by: duration))
            }
        }
    }
}

/// The step doubles of one world.
struct StepDoubles {
    /// The rows.
    let store: MemoryStepStore
    let answers = MemoryStepAnswers()
    /// The grants the allow check reads.
    let grants = MemoryStepGrants()
    /// The homeserver clock.
    let clock = SetServerClock()
    /// The legacy URL elicitations, yielding into the server's change feeds.
    let elicitations: StepElicitations

    /// Doubles recording into `trace`, their change feeds on `time`.
    init(trace: StepTrace, time: TimeSource) {
        store = MemoryStepStore(trace: trace)
        elicitations = StepElicitations(feeds: AccessChangeFeeds(time: time))
    }

    var services: StepServices {
        StepServices(store: store, answers: answers, grants: grants, serverClock: clock, elicitations: elicitations)
    }
}
