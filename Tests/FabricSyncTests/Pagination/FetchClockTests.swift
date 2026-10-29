import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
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
        await fixture.clock.advance(by: .seconds(3_600))

        // Act
        _ = await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(30)))

        // Assert
        #expect(probe.paginationBeginnings().map { start.duration(to: $0) } == [.seconds(3_600)])
    }

    /// A page request that fails after the process clock moved an hour counts its attempt in a commit that begins at
    /// the moved instant.
    @Test func failedPageCommitBeginsAtTheInjectedClocksInstant() async throws {
        // Arrange
        let probe = ContextProbe()
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "pf", head: 31), projections: [probe])
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let gap = try #require(try await fixture.shape().gaps.first?.id)
        await fixture.server.script(.messages, .failure(.serverUnavailable(status: 503)))
        let start = fixture.time.continuousNow
        await fixture.clock.advance(by: .seconds(3_600))

        // Act
        let result = await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(5)))

        // Assert
        #expect(result == .failing(gap, .serverTransient))
        #expect(probe.paginationBeginnings().map { start.duration(to: $0) } == [.seconds(3_600)])
    }

    /// The user's retry of an unavailable gap, an hour of process time after the refusal was committed, resets it in a
    /// commit that begins at the moved instant.
    @Test func gapResetCommitBeginsAtTheInjectedClocksInstant() async throws {
        // Arrange
        let probe = ContextProbe()
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "gr", head: 31), projections: [probe])
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let gap = try #require(try await fixture.shape().gaps.first?.id)
        await fixture.server.script(.messages, .failure(.rejected(.forbidden, status: 403)))
        let refused = await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(5)))
        let start = fixture.time.continuousNow
        await fixture.clock.advance(by: .seconds(3_600))

        // Act
        try await fixture.controller.resetUnavailable(gap)

        // Assert
        #expect(refused == .unavailable(gap))
        #expect(try await fixture.fill(of: gap) == GapFillRow(fill: .idle, attempts: 0, lastFailure: nil))
        #expect(probe.paginationBeginnings().map { start.duration(to: $0) } == [.zero, .seconds(3_600)])
    }

    /// An event fetched by ID after the process clock moved an hour is committed at the moved instant.
    @Test func fetchedEventCommitBeginsAtTheInjectedClocksInstant() async throws {
        // Arrange
        let probe = ContextProbe()
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "fe", head: 21), projections: [probe])
        try await fixture.createRoom()
        let loader = EventLoader(
            sender: fixture.server, account: fixture.schema.store.account, readers: fixture.readers, writer: fixture.writer,
            settlement: FetchedEventSettlement(account: PaginationFixture.me, payloads: NoStoredPayloads()), time: fixture.time)
        let target = try fixture.room.eventID(7)
        let start = fixture.time.continuousNow
        await fixture.clock.advance(by: .seconds(3_600))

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
        await fixture.clock.advance(by: .seconds(3_600))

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
        await fixture.server.script(.threads, .body(["chunk": [fixture.server.eventJSON(4, of: fixture.room)]]))
        let loader = ThreadLoader(
            sender: fixture.server, account: fixture.schema.store.account, readers: fixture.readers, writer: fixture.writer,
            settlement: FetchedEventSettlement(account: PaginationFixture.me, payloads: NoStoredPayloads()), time: fixture.time)
        let start = fixture.time.continuousNow
        await fixture.clock.advance(by: .seconds(3_600))

        // Act
        let page = try await loader.threadList(of: fixture.room.room, from: nil, trace: .random())

        // Assert
        #expect(page.roots == [try fixture.room.eventID(4)])
        #expect(probe.paginationBeginnings().map { start.duration(to: $0) } == [.seconds(3_600)])
    }

    /// A page of a thread gap fetched after the process clock moved an hour is committed at the moved instant.
    @Test func threadGapFillCommitBeginsAtTheInjectedClocksInstant() async throws {
        // Arrange
        let probe = ContextProbe()
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "tg", head: 31), projections: [probe])
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let reply = ThreadLiveReply(event: try fixture.room.eventID(26), root: try fixture.room.eventID(25))
        let batch = ThreadLiveBatch(room: fixture.room.room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
        try await fixture.write { txn throws(StoreFailure) in try ThreadOrder.appendLive([reply], batch: batch, in: &txn) }
        let gapID = try #require(try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(ThreadGapIDs.all, NoBindings()).first })
        await fixture.server.script(.relations, .body(["chunk": []]))
        let loader = ThreadLoader(
            sender: fixture.server, account: fixture.schema.store.account, readers: fixture.readers, writer: fixture.writer,
            settlement: FetchedEventSettlement(account: PaginationFixture.me, payloads: NoStoredPayloads()), time: fixture.time)
        let start = fixture.time.continuousNow
        await fixture.clock.advance(by: .seconds(3_600))

        // Act
        let filled = try await loader.fill(try ThreadGapID(gapID), trace: .random())

        // Assert
        #expect(filled == .placed(replies: 0, gap: .closed))
        #expect(probe.paginationBeginnings().map { start.duration(to: $0) } == [.seconds(3_600)])
    }

    /// A space hierarchy page stored after the process clock moved an hour begins at the moved instant and keeps the
    /// instant its response was received.
    @Test func hierarchyPageCommitBeginsAtTheInjectedClocksInstant() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "hp", head: 11))
        let cache = SpaceHierarchyCache(
            sender: fixture.server, account: fixture.schema.store.account, writer: fixture.writer, readers: fixture.readers, time: fixture.time)
        let received = fixture.time.continuousNow
        await fixture.clock.advance(by: .seconds(3_600))

        // Act
        let context = cache.pageContext(receivedAt: received)

        // Assert
        #expect(received.duration(to: context.now) == .seconds(3_600))
        #expect(context.receivedAt == received)
    }

    /// Hierarchy pages discarded after the process clock moved an hour are discarded in a commit that begins, and is
    /// received, at the moved instant.
    @Test func hierarchyTrimCommitBeginsAtTheInjectedClocksInstant() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "ht", head: 11))
        let cache = SpaceHierarchyCache(
            sender: fixture.server, account: fixture.schema.store.account, writer: fixture.writer, readers: fixture.readers, time: fixture.time)
        let start = fixture.time.continuousNow
        await fixture.clock.advance(by: .seconds(3_600))

        // Act
        let context = cache.trimContext()

        // Assert
        #expect(start.duration(to: context.now) == .seconds(3_600))
        #expect(context.receivedAt == context.now)
    }
}

/// The rowids of every thread gap, oldest first.
private enum ThreadGapIDs: StoreQuery {
    /// Every gap.
    case all

    /// Nothing.
    typealias Bindings = NoBindings
    /// One rowid.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT gap_id FROM thread_gap ORDER BY gap_id" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
