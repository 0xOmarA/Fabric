import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Synchronization
import Testing

/// The `now` of every fetch commit is the injected continuous clock's reading (backbone 3.7, CR-W6-4): the ledger
/// judges a ring's time since receipt and the late-sound window as a later transaction's `now` minus an earlier receipt,
/// so a page, a fetched event or a context island committed after a jump of the process clock (a machine sleep in a
/// test host) must begin at the jumped instant, never at the system clock behind it.
@Suite(.serialized, .scratchDirectory)
struct FetchClockTests {
    /// A page committed an hour of process time after the clock's start begins exactly an hour after it.
    @Test func pageCommitBeginsAtTheInjectedClocksInstant() async throws {
        // Arrange
        let probe = ContextProbe()
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "pc", head: 101), projections: [probe])
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let gap = try #require(try await fixture.shape().gaps.first?.id)
        let start = fixture.time.continuousNow
        fixture.clock.advance(by: .seconds(3_600))

        // Act
        _ = await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(30)))

        // Assert
        #expect(probe.paginationBeginnings().map { start.duration(to: $0) } == [.seconds(3_600)])
    }

    /// An event fetched by ID after the process clock moved an hour is committed at the moved instant.
    @Test func fetchedEventCommitBeginsAtTheInjectedClocksInstant() async throws {
        // Arrange
        let probe = ContextProbe()
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "fe", head: 21), projections: [probe])
        try await fixture.createRoom()
        let loader = EventLoader(
            sender: fixture.server, account: fixture.schema.store.account, readers: fixture.readers, writer: fixture.writer,
            settlement: FetchedEventSettlement(account: PaginationFixture.me, eraser: NoStoredPayloads()), time: fixture.time)
        let target = try fixture.room.eventID(7)
        let start = fixture.time.continuousNow
        fixture.clock.advance(by: .seconds(3_600))

        // Act
        let loaded = await loader.load(target, in: fixture.room.room, trace: .random())

        // Assert
        guard case .stored = loaded else {
            Issue.record("not stored: \(loaded)")
            return
        }
        #expect(probe.paginationBeginnings().map { start.duration(to: $0) } == [.seconds(3_600)])
    }

    /// A permalink's context island fetched after the process clock moved an hour is committed at the moved instant.
    @Test func contextIslandCommitBeginsAtTheInjectedClocksInstant() async throws {
        // Arrange
        let probe = ContextProbe()
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "ci", head: 61), projections: [probe])
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let focus = try fixture.room.eventID(20)
        let start = fixture.time.continuousNow
        fixture.clock.advance(by: .seconds(3_600))

        // Act
        let opened = await fixture.controller.paginate(.focus(fixture.room.room, focus))

        // Assert
        guard case .focused(.placed) = opened else {
            Issue.record("not placed: \(opened)")
            return
        }
        #expect(probe.paginationBeginnings().map { start.duration(to: $0) } == [.seconds(3_600)])
    }

    /// A page of the thread list fetched after the process clock moved an hour is committed at the moved instant.
    @Test func threadListCommitBeginsAtTheInjectedClocksInstant() async throws {
        // Arrange
        let probe = ContextProbe()
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "tl", head: 11), projections: [probe])
        try await fixture.createRoom()
        await fixture.server.script(.other, .body(["chunk": [fixture.server.eventJSON(4, of: fixture.room)]]))
        let loader = ThreadLoader(
            sender: fixture.server, account: fixture.schema.store.account, readers: fixture.readers, writer: fixture.writer,
            settlement: FetchedEventSettlement(account: PaginationFixture.me, eraser: NoStoredPayloads()), time: fixture.time)
        let start = fixture.time.continuousNow
        fixture.clock.advance(by: .seconds(3_600))

        // Act
        let page = try await loader.threadList(of: fixture.room.room, from: nil, trace: .random())

        // Assert
        #expect(page.roots == [try fixture.room.eventID(4)])
        #expect(probe.paginationBeginnings().map { start.duration(to: $0) } == [.seconds(3_600)])
    }
}

/// A projection over every primary input that records the `now` of each pagination-origin transaction it runs in.
final class ContextProbe: Projection {
    /// `ContextProbe`.
    static let name = ProjectionName("ContextProbe")
    /// The last stage, so it runs after every change of the transaction.
    static let stage = ProjectionStage.deferredMarks
    /// Every input but its own output.
    static let inputs = Set(InputKind.allCases).subtracting([output])
    /// Search coverage, which nothing else in these fixtures produces or reads.
    static let output = InputKind.searchCoverage

    /// The recorded beginnings.
    private let log = Mutex<[ContinuousClock.Instant]>([])

    /// A probe with nothing recorded.
    init() {}

    /// The `now` of every pagination-origin transaction it ran in, in commit order.
    func paginationBeginnings() -> [ContinuousClock.Instant] {
        log.withLock { $0 }
    }

    /// Records the transaction's `now` when the transaction is a pagination commit.
    func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .pagination = txn.origin else {
            return
        }
        let now = txn.context.now
        log.withLock { $0.append(now) }
    }

    /// Nothing is derived.
    func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {}

    /// An empty digest.
    func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }

    /// An empty digest.
    func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        ProjectionDigester().finish()
    }
}
