import FabricAPI
import FabricAgentAccess
import FabricCore
import FabricJSON
import FabricMCP
import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricWork
import Foundation
import Synchronization

/// The `access_step` rows in memory, with the trace of their writes, so a test reads what the gateway stored and moved.
actor MemoryStepStore: StepStore {
    /// The trace.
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

    /// The row of `id`.
    func step(_ id: StepID) async throws(StoreFailure) -> AccessStepRow? {
        rows[id]
    }

    /// The row of `command`.
    func step(command: CommandID) async throws(StoreFailure) -> AccessStepRow? {
        rows.values.first { $0.command == command }
    }

    /// The open row of a call.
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
    /// The subscribers.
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

    /// Whether `room` is visible.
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
    /// The reading.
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
    /// The answers.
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

    /// The services over the doubles.
    var services: StepServices {
        StepServices(store: store, answers: answers, grants: grants, serverClock: clock, elicitations: elicitations)
    }
}

/// A daily byte quota in memory that records each charge and refuses past `limit`.
final class MemoryUploadQuota: UploadQuota {
    /// The bytes charged so far.
    private let charged = Mutex<[Int64]>([])
    /// The most bytes a day.
    let limit: Int64
    /// The trace.
    let trace: StepTrace

    /// A quota of `limit` bytes recording into `trace`.
    init(limit: Int64, trace: StepTrace) {
        self.limit = limit
        self.trace = trace
    }

    /// Charges `bytes` unless the day's total would pass the limit.
    func charge(bytes: Int64, client: ClientKey, account: AccountKey) async -> RateDecision {
        trace.record("quota \(bytes)")
        return charged.withLock { charged in
            guard charged.reduce(0, +) + bytes <= limit else {
                return .refused(retryAfter: .seconds(3_600))
            }
            charged.append(bytes)
            return .granted
        }
    }

    /// The charges, in order.
    var charges: [Int64] {
        charged.withLock { $0 }
    }
}

/// A client's bridge in memory: files by path with the stat the bridge would answer, and the trace of each stat and read.
final class MemoryBridgeFiles: BridgeFileTransfers, FileTransferSource {
    /// One file.
    struct File: Sendable {
        /// What the stat answers.
        let stat: BridgeFileStat
        /// Its bytes.
        let bytes: Data
    }

    /// The files by path.
    private let files = Mutex<[String: File]>([:])
    /// The paths whose reads wait on `CallLatches` under a key before they send anything.
    private let holds = Mutex<[String: Int64]>([:])
    /// The trace.
    private let trace: StepTrace

    /// A bridge recording into `trace`.
    init(trace: StepTrace) {
        self.trace = trace
    }

    /// Puts `bytes` at `path`, resolving to `resolved` on `device`.
    func put(_ bytes: Data, at path: String, resolved: String? = nil, device: Int64 = 9, modified: Int64 = 1_700_000_000) {
        let stat = BridgeFileStat(
            resolvedPath: resolved ?? path, device: device, inode: 42, size: Int64(bytes.count), modifiedSeconds: modified, modifiedNanoseconds: 0)
        files.withLock { $0[path] = File(stat: stat, bytes: bytes) }
    }

    /// Reads of `path` arrive at `CallLatches` under `key` and send their bytes only once the test releases it, so a
    /// test can hold a transfer running.
    func hold(_ path: String, under key: Int64) {
        holds.withLock { $0[path] = key }
    }

    /// This bridge for every connection.
    func transfers(for connection: Int) -> (any BridgeFileTransfers)? {
        self
    }

    /// The stat of `path`.
    func stat(_ path: String) async -> BridgeStatAnswer {
        trace.record("statFile")
        guard let file = files.withLock({ $0[path] }) else {
            return .refused(.unreadable(.notFound))
        }
        return .found(file.stat)
    }

    /// The file's bytes in one chunk, refused as changed unless the stat still matches.
    func read(_ path: String, expected: BridgeFileStat, maxBytes: Int64) -> TrackedStream<BridgeReadPart> {
        trace.record("readFile")
        let pair = TrackedStream<BridgeReadPart>.makeStream()
        guard let file = files.withLock({ $0[path] }), file.stat == expected else {
            _ = pair.continuation.yield(.refused(.unreadable(.changed)))
            pair.continuation.finish()
            return pair.stream
        }
        guard let key = holds.withLock({ $0[path] }) else {
            _ = pair.continuation.yield(.chunk(file.bytes))
            _ = pair.continuation.yield(.end(size: Int64(file.bytes.count)))
            pair.continuation.finish()
            return pair.stream
        }
        let continuation = pair.continuation
        Task {
            await CallLatches.shared.arrive(key)
            _ = continuation.yield(.chunk(file.bytes))
            _ = continuation.yield(.end(size: Int64(file.bytes.count)))
            continuation.finish()
        }
        return pair.stream
    }
}

/// Staging folders under the case's scratch folder, one per account, made on first use, so a world that never stages
/// makes no folder.
final class ScratchStaging: StagingFolders {
    /// The root, made on first use.
    private let root = Mutex<URL?>(nil)
    /// The census.
    let census = ResourceCensus.standalone()

    /// The account's staging folder; its account directory is made here, as the store's creation makes it.
    func folder(for account: AccountKey) throws(ToolError) -> AccountFolder {
        let directory = try accountDirectory(account)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw .accountUnavailable(.storage)
        }
        return AccountFolder(["staging"], in: directory)
    }

    /// The staged files of `account` now.
    func stagedFiles(of account: AccountKey) -> [URL] {
        guard let directory = try? accountDirectory(account) else {
            return []
        }
        let folder = directory.appending(path: "staging", directoryHint: .isDirectory)
        return (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
    }

    /// The account's directory under the root.
    private func accountDirectory(_ account: AccountKey) throws(ToolError) -> URL {
        let made: URL? = root.withLock { root in
            if root == nil {
                root = try? TestScratch.newFolder(named: "accounts")
            }
            return root
        }
        guard let made else {
            throw .accountUnavailable(.storage)
        }
        return made.appending(path: account.rawValue, directoryHint: .isDirectory)
    }
}

/// The file doubles of one world.
struct FileDoubles {
    /// The bridge.
    let bridge: MemoryBridgeFiles
    /// The quota.
    let quota: MemoryUploadQuota
    /// The staging folders.
    let staging: ScratchStaging
    /// The home folder the policy judges against.
    static let home = "/Users/alice"

    /// Doubles recording into `trace`, staging under the case's scratch folder.
    init(trace: StepTrace) {
        bridge = MemoryBridgeFiles(trace: trace)
        quota = MemoryUploadQuota(limit: 10 * 1_024 * 1_024, trace: trace)
        staging = ScratchStaging()
    }

    /// The services over the doubles.
    var services: FileServices {
        services(transfers: bridge)
    }

    /// The services over the doubles with the bridge transfers of `transfers`.
    func services(transfers: any FileTransferSource) -> FileServices {
        FileServices(
            policy: FileReadPolicy(home: Self.home, dataRoot: "/Users/alice/Library/Application Support/Fabric", bootDevices: [1]), quota: quota,
            transfers: transfers, staging: staging)
    }
}
