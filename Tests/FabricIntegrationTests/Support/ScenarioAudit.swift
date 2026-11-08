import FabricCore
import FabricStore
import FabricSync
import FabricWork
import Foundation
import Synchronization
import Testing

/// BB-A9 `incrementalProjectionsEqualRebuild` at the end of every integration scenario (backbone 2.3, 10.6; C23):
/// once a scenario's body returns, every account store opened inside it is audited with `ProjectionAudit` over the
/// projections its writers maintained, for every room the store has interned and for `.account`, and each mismatch
/// fails the test as an issue naming the projection and the scope, and for `UnreadCounts` the stored and the rebuilt
/// rows, so a mismatch seen once names its difference.
///
/// The scenario fixtures open the scope (`NetFixture.with`, which every tuwunel fixture runs inside;
/// `RuntimeScenario.with`; the `.scenarioAudit` trait for suites whose fixtures run without a server) and the code
/// that builds a writer registers the store with `register`; nested scopes join the outermost one, so a store is
/// audited once, when the whole scenario has ended. A registration outside any scope is itself an issue, so a new
/// fixture cannot open a store that escapes the audit. A scenario whose body throws has already failed and is not
/// audited, and a store a scenario deleted (an account it removed) has nothing left to audit.
///
/// The audit compares what production's audit would compare: that one runs at idle priority, after the `recount` job
/// (DC 4.2, level 2) has drained, and the recount's commit is `UnreadCounts.rebuildRoom` of each room it marked. A room a
/// push-rule change left flagged `rulesChanged` with its `recount` mark still queued (the scenario's owner runs no
/// deferred jobs) therefore has its counts compared only once recounted, where they equal the rebuild by construction,
/// so its `UnreadCounts` scope is left out; every other projection of the room, and the counts of every room without a
/// queued recount, are compared.
///
/// The audit is the weaker oracle (the rebuild is Fabric's own); each scenario keeps its third-party state oracle.
///
/// ```swift
/// try await ScenarioAudit.scope {
///     ScenarioAudit.register(store: store, sealing: keys, projections: projections)
///     ...                                  // the scenario
/// }                                        // every registered store is audited here
/// ```
enum ScenarioAudit {
    /// Whether the current task runs inside a scenario's audit scope; nested tasks inherit it.
    @TaskLocal private static var state = ScenarioAuditState.outside

    /// Where findings go: issues of the running test unless a test of the audit itself collects them.
    @TaskLocal static var reporting = ScenarioAuditReporting.issues

    /// Runs `body` as one scenario and audits every store registered inside it once `body` returns; inside an
    /// enclosing scope it only runs `body`, which the enclosing scope audits. Findings are issues of the running test.
    static func scope<Result: Sendable>(_ body: () async throws -> Result) async throws -> Result {
        try await scope(reportingAt: #_sourceLocation, body)
    }

    /// `scope(_:)` with findings recorded at `sourceLocation` (the test's own, for the trait).
    static func scope<Result: Sendable>(reportingAt sourceLocation: SourceLocation, _ body: () async throws -> Result) async throws -> Result {
        if case .inside = state {
            return try await body()
        }
        let stores = AuditedStores()
        let result = try await $state.withValue(.inside(stores)) {
            try await body()
        }
        for store in stores.registered {
            report(await audit(store), sourceLocation: sourceLocation)
        }
        return result
    }

    /// Records that a writer maintaining `projections` was built over `store`, whose sealed columns `sealing` opens.
    /// A writer that maintains no projection leaves nothing to audit and needs no scenario.
    static func register(store: StoreLocation, sealing: any SealingKeyProvider, projections: [any Projection]) {
        guard !projections.isEmpty else {
            return
        }
        switch state {
        case .inside(let stores):
            stores.register(AuditedStore(location: store, sealing: sealing, projections: projections))
        case .outside:
            report([.outsideScenario(store.paths.store.lastPathComponent)], sourceLocation: #_sourceLocation)
        }
    }

    /// The findings of one store's audit.
    private static func audit(_ store: AuditedStore) async -> [ScenarioAuditFinding] {
        guard FileManager.default.fileExists(atPath: store.location.paths.store.path(percentEncoded: false)) else {
            return []
        }
        do {
            let readers = try ReaderPool(store: store.location, connections: ReaderCount(1), profile: .host, sealing: store.sealing)
            let rooms = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(InternedRooms.all, NoBindings()) }.value
            let scopes = [DirtyScope.account] + (try rooms.map { DirtyScope.room(try RoomId($0)) })
            let report = try await ProjectionAudit(registry: try ProjectionRegistry(store.projections), readers: readers).audit(scopes)
            let recounting = try await readers.read { snapshot throws(StoreFailure) in try QueuedRecounts.rooms(in: snapshot) }.value
            let counts = store.projections.lazy.compactMap { $0 as? UnreadCounts }.first
            var findings: [ScenarioAuditFinding] = []
            for mismatch in report.mismatches where mismatch.projection != UnreadCounts.name || !recounting.contains(mismatch.scope) {
                let rows = try await difference(of: mismatch, counts: counts, readers: readers)
                findings.append(.mismatch(projection: mismatch.projection, scope: mismatch.scope, rows: rows))
            }
            return findings
        } catch {
            return [.unreadable(String(describing: error))]
        }
    }

    /// What a finding says of `mismatch`'s rows: the stored and the rebuilt unread count rows when the counts differ,
    /// so a rare flip names its difference; the digests alone for every other projection.
    private static func difference(of mismatch: ProjectionMismatch, counts: UnreadCounts?, readers: ReaderPool) async throws -> MismatchRows {
        guard mismatch.projection == UnreadCounts.name, let counts else {
            return .digestsOnly
        }
        let scope = mismatch.scope
        return .unreadCounts(try await readers.read { snapshot throws(StoreFailure) in try counts.auditRows(scope, from: snapshot) }.value)
    }

    /// Hands `findings` to the current reporting.
    private static func report(_ findings: [ScenarioAuditFinding], sourceLocation: SourceLocation) {
        switch reporting {
        case .issues:
            for finding in findings {
                Issue.record(Comment(rawValue: finding.description), sourceLocation: sourceLocation)
            }
        case .collecting(let collector):
            collector.append(findings)
        }
    }
}

/// Whether a task runs inside a scenario's audit scope.
private enum ScenarioAuditState: Sendable {
    /// No scenario: a registration is an issue.
    case outside
    /// Inside a scenario whose registered stores are these.
    case inside(AuditedStores)
}

/// Where the audit's findings go.
enum ScenarioAuditReporting: Sendable {
    /// Every finding is an issue of the running test (every scenario).
    case issues
    /// Findings are kept for a test of the audit itself to assert on.
    case collecting(ScenarioAuditFindings)
}

/// One thing the end-of-scenario audit found.
enum ScenarioAuditFinding: Sendable, Hashable, CustomStringConvertible {
    /// A projection's stored rows for a scope differ from its rebuild from primary data, with what the audit read of
    /// the two.
    case mismatch(projection: ProjectionName, scope: DirtyScope, rows: MismatchRows)
    /// The store could not be audited (opening, reading or the registry failed); the error's description.
    case unreadable(String)
    /// A store (its file name) was registered outside any scenario's scope, so nothing would audit it.
    case outsideScenario(String)

    /// The issue's text.
    var description: String {
        switch self {
        case .mismatch(let projection, let scope, let rows):
            "BB-A9: projection \(projection.rawValue) of \(scope.encoded) differs from its rebuild at the end of the scenario\(rows.description)"
        case .unreadable(let error): "BB-A9: the store could not be audited at the end of the scenario: \(error)"
        case .outsideScenario(let file): "BB-A9: store \(file) was opened outside a scenario's audit scope"
        }
    }
}

/// What a mismatch finding carries of the rows that differ.
enum MismatchRows: Sendable, Hashable, CustomStringConvertible {
    /// Only the digests are compared: the projection has no row reading for findings.
    case digestsOnly
    /// The room's stored unread count rows and the rows a rebuild sets against them (`UnreadCounts.auditRows`).
    case unreadCounts(UnreadAuditRows)

    /// The finding's text after the projection and scope: empty for digests, else both row lists.
    var description: String {
        switch self {
        case .digestsOnly:
            ""
        case .unreadCounts(let rows):
            "; stored rows [\(rows.stored.map(\.description).joined(separator: "; "))]; rebuilt rows [\(rows.rebuilt.map(\.description).joined(separator: "; "))]"
        }
    }
}

/// The findings a test of the audit collects instead of failing on them.
final class ScenarioAuditFindings: Sendable {
    /// Every finding, in order.
    private let findings = Mutex<[ScenarioAuditFinding]>([])

    /// An empty collector.
    init() {}

    /// Keeps `more`.
    func append(_ more: [ScenarioAuditFinding]) {
        findings.withLock { $0.append(contentsOf: more) }
    }

    /// Everything collected so far.
    var all: [ScenarioAuditFinding] {
        findings.withLock { $0 }
    }
}

/// One store a scenario opened, with what its writers maintained.
private struct AuditedStore: Sendable {
    /// The store.
    let location: StoreLocation
    /// Opens its sealed columns.
    let sealing: any SealingKeyProvider
    /// The projections every writer over the store maintained, in the latest writer's order.
    let projections: [any Projection]
}

/// The stores registered in one scenario, keyed by their file so a store owned again (a reopened owner, another
/// owner type over the same fixture) stays one entry.
private final class AuditedStores: Sendable {
    /// The entries in registration order.
    private let stores = Mutex<[AuditedStore]>([])

    /// An empty scenario.
    init() {}

    /// Adds `store`, or narrows the entry of the same file to the projections every writer maintained: a
    /// projection one writer did not maintain has rows only a rebuild could make consistent.
    func register(_ store: AuditedStore) {
        stores.withLock { stores in
            guard let index = stores.firstIndex(where: { $0.location.paths.store == store.location.paths.store }) else {
                stores.append(store)
                return
            }
            let earlier = Set(stores[index].projections.map { type(of: $0).name })
            stores[index] = AuditedStore(
                location: store.location, sealing: store.sealing, projections: store.projections.filter { earlier.contains(type(of: $0).name) })
        }
    }

    /// Every registered store.
    var registered: [AuditedStore] {
        stores.withLock { $0 }
    }
}

/// Every room the store has interned: each one any projection may hold rows for.
private enum InternedRooms: StoreQuery {
    /// All of them, in interning order.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// The room ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT room_id FROM room_ref ORDER BY room_nid" }
    /// `core`.
    var module: SchemaModuleID { .core }
}

/// The rooms whose `recount` job mark (`UnreadRecountJob`) is still queued: a push-rule change flagged their counts
/// `rulesChanged` and the job's next chunk replaces them with their rebuild.
enum QueuedRecounts: StoreQuery {
    /// Every queued mark.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// The mark's item: the room integer, eight bytes big-endian.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT item FROM job_mark WHERE job = 'recount'" }  // UnreadRecountJob.name
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }

    /// The scopes of the rooms with a queued recount in `snapshot`.
    static func rooms(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Set<DirtyScope> {
        var rooms: Set<DirtyScope> = []
        for item in try snapshot.query(Self.all, NoBindings()) {
            let value = item.reduce(Int64(0)) { ($0 << 8) | Int64($1) }
            guard let nid = try? RoomNid(value), case .interned(let room) = try snapshot.identifier(of: nid) else {
                continue
            }
            rooms.insert(.room(room))
        }
        return rooms
    }
}

/// The trait that gives each test case of a suite whose fixtures run without a server a scenario's audit scope
/// (`ScenarioAudit.scope`); list it after `.scratchDirectory`, whose folder must outlive the audit.
struct ScenarioAuditTrait: TestTrait, SuiteTrait, TestScoping {
    /// A suite's trait reaches every test inside it.
    var isRecursive: Bool { true }

    /// Scopes each test case.
    func scopeProvider(for test: Test, testCase: Test.Case?) -> ScenarioAuditTrait? {
        testCase == nil ? nil : self
    }

    /// Runs the test case as one scenario.
    @concurrent func provideScope(
        for test: Test, testCase: Test.Case?, performing function: @concurrent @Sendable () async throws -> Void
    ) async throws {
        try await ScenarioAudit.scope(reportingAt: test.sourceLocation) {
            try await function()
        }
    }
}

extension Trait where Self == ScenarioAuditTrait {
    /// The end-of-scenario audit for every test case the trait applies to (`ScenarioAuditTrait`).
    static var scenarioAudit: Self { ScenarioAuditTrait() }
}
