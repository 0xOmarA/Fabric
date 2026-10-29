import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation

/// The folders and the kill boundary of one real-kill parity test (docs/TESTING.md rule 5, ES 1.13.5).
///
/// One seeded root is cloned three times. A counting dry run of the workload on the first clone lists the boundaries it
/// reaches and picks the kill boundary: the workload's last `shared.<kind>.beforeCommit`, with its ordinal in the world.
/// A child process runs the workload on the second clone and is killed with `SIGKILL` there; a crash world runs it on
/// the third and halts there. The two roots are then compared.
struct ParityRun: Sendable {
    /// The store kind.
    let store: ParityStore
    /// The root the child works on and dies on.
    let childRoot: URL
    /// The root the in-process halt works on; after the halt it holds the clone taken at the boundary.
    let haltRoot: URL
    /// The kill boundary's point name.
    let point: String
    /// Its ordinal among the world's reaches of that name.
    let occurrence: Int

    /// Seeds the store kind's root in a new folder of the test's scratch scope, clones it and dry-runs the workload.
    static func prepare(_ store: ParityStore) async throws -> ParityRun {
        let folder = try TestScratch.newFolder(named: "parity-\(store.rawValue)")
        let seed = folder.appending(path: "seed", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: seed, withIntermediateDirectories: false)
        try await store.seed(seed)
        let roots = ["dry", "child", "halt"].map { folder.appending(path: $0, directoryHint: .isDirectory) }
        for root in roots {
            try FileManager.default.copyItem(at: seed, to: root)
        }
        let dry = roots[0]
        let reached = try await CrashPoints.withRules([], world: dry) { scope in
            try await store.operate(dry)
            return scope.boundaries
        }
        guard let boundary = reached.last(where: { $0.point.name == store.boundaryName }) else {
            throw ParityFailure.boundaryNotReached(store.boundaryName)
        }
        return ParityRun(
            store: store, childRoot: roots[1], haltRoot: roots[2], point: boundary.point.name,
            occurrence: boundary.occurrence)
    }

    /// The rule that halts the workload at the kill boundary, the same in the child and in process.
    var rule: CrashScopeRule {
        CrashScopeRule(name: point, match: .occurrence(occurrence), action: .halt)
    }

    /// The kill boundary as a crash scope writes it, `name#k`.
    var boundary: String {
        "\(point)#\(occurrence)"
    }

    /// Runs the workload in a crash world over the halt root, halted at the kill boundary, and returns where the world
    /// was killed and the out-of-scope reaches it recorded.
    func haltInProcess() async throws -> ParityHalt {
        let world = try CrashWorld(root: haltRoot)
        let store = store
        let run = try await world.run(rules: [rule]) { (process: CrashProcess) async throws -> Void in
            try await store.operate(process.incarnation.root)
        }
        switch run.end {
        case .survived: return ParityHalt(killedAt: .survived, faults: run.faults)
        case .killed(let boundary): return ParityHalt(killedAt: .killed(boundary.text), faults: run.faults)
        }
    }

    /// The logical digest of the store under `root`.
    func digest(of root: URL) throws -> ParityDigest {
        try ParityDigest.read(try store.file(in: root), leavingOut: store.sealedColumns)
    }
}

/// How the in-process run of a workload ended.
struct ParityHalt: Sendable, Equatable {
    /// Where the crash world was killed.
    let killedAt: ParityHaltEnd
    /// The store boundaries under the root that a task outside the world's scope reached (none in a sound run).
    let faults: [CrashScopeFault]
}

/// Whether the in-process run was killed, and at which boundary.
enum ParityHaltEnd: Sendable, Equatable {
    /// No `halt` matched: the boundary was never reached.
    case survived
    /// Halted at this boundary (`name#k`).
    case killed(String)
}

/// The inbox case's successor: the account's owner reads, imports and delivers what the inbox holds.
enum ParityInbox {
    /// Every inbox row under `root`, decoded and unsealed, as a successor reads it.
    static func entries(_ root: URL) async throws -> [InboxEntry] {
        let inbox = try await InboxWriter.open(
            try ParityAccount.location(root).paths, profile: .agent, sealing: try ParityKeys(), modules: .inbox)
        return try await inbox.entries(limit: 16)
    }

    /// Owns the account store under `root`, imports the inbox with the production importer and runs the intent engine
    /// on `time` until it is quiescent.
    static func importAndDeliver(_ root: URL, server: ParityServer, time: ManualTimeSource) async throws
        -> ParityInboxSuccession
    {
        let store = try ParityAccount.location(root)
        let keys = try ParityKeys()
        let lease = try await FileLeaseAcquirer(modules: try ParityAccount.accountModules())
            .acquire(store, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: keys, feed: feed)
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys)
        var kinds = IntentKindRegistry()
        try kinds.register(ParitySendKind(server: server))
        var handlers = CommandHandlerRegistry()
        try handlers.register(ParitySendHandler(creator: IntentCreator(kinds: kinds)))
        let inbox = try await InboxWriter.open(store.paths, profile: .app, sealing: keys, modules: .inbox)
        let importer = CommandImporter(inbox: inbox, writer: writer, handlers: handlers, time: time.timeSource)
        let report = try await importer.importPending()
        let engine = IntentEngine(
            writer: writer, readers: readers, feed: feed, kinds: kinds, conditions: ParityConditions(),
            time: time.timeSource, jitter: .none)
        let quiescence = try await engine.runUntilQuiescent()
        await engine.stop()
        let left = try await inbox.entries(limit: 16)
        await writer.release()
        return ParityInboxSuccession(report: report, quiescence: quiescence, inboxAfterImport: left)
    }
}

/// What the inbox successor did.
struct ParityInboxSuccession: Sendable {
    /// The import.
    let report: ImportReport
    /// Where the engine stood when it was quiescent.
    let quiescence: EngineQuiescence
    /// The inbox rows left after the import.
    let inboxAfterImport: [InboxEntry]
}

extension InboxEntry {
    /// The row's command ID, readable or not.
    var parityCommandID: CommandID {
        switch self {
        case .readable(let row): row.id
        case .unreadable(_, let id, _): id
        }
    }
}
