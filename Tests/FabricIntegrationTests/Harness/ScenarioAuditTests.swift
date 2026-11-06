import FabricCore
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// The end-of-scenario audit (BB-A9, `ScenarioAudit`): the scenario fixtures audit every store opened inside them
/// once the scenario's body returns, and a store opened outside any scenario is itself reported. The audit's
/// findings are collected here instead of failing the test, so each test asserts exactly what the audit found.
@Suite(.scratchDirectory)
struct ScenarioAuditTests {
    /// BB-A9 in the fixtures: a sync engine scenario against tuwunel whose body leaves a room's unread counts
    /// different from what a rebuild computes (a write that bypasses `UnreadCounts`, as a bug in an incremental
    /// `apply` would leave them) ends with the audit naming `UnreadCounts` of that room, and nothing outside it; the
    /// finding carries the stored rows (every one with the corrupted counts) and the rebuilt rows (none with them).
    @Test
    func engineScenarioEndingWithDriftedCountsReportsTheProjectionOfThatRoom() async throws {
        // Arrange
        let findings = ScenarioAuditFindings()
        let drifted = RoomBox()

        // Act
        try await ScenarioAudit.$reporting.withValue(.collecting(findings)) {
            try await EngineFixture.with { fixture in
                let room = try await fixture.createRoom(name: "Drift")
                let event = try await fixture.send("counted", to: room)
                let owner = try await fixture.acquire()
                try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(event, in: room, snapshot) }
                try await owner.write { txn throws(StoreFailure) in try txn.execute(RoomCorruption.counts, room.rawValue, effect: .bookkeeping) }
                await owner.release()
                drifted.keep(room)
            }
        }

        // Assert
        let room = try #require(drifted.room)
        let counts = findings.all.compactMap { Self.unreadRows(of: room, $0) }
        let rows = try #require(counts.first)
        #expect(counts.count == 1)
        #expect(findings.all.allSatisfy { Self.unreadRows(of: room, $0) != nil || Self.isRoomListOf(room, $0) })
        #expect(!rows.stored.isEmpty && rows.stored.allSatisfy { $0.description.contains("unread 99, notify 99, highlight 7,") })
        #expect(!rows.rebuilt.isEmpty && !rows.rebuilt.contains { $0.description.contains("unread 99,") })
    }

    /// A scenario that ends while a room waits for its recount (a push rule muting it arrived through sync while it
    /// had an unread message from Bob, so its counts are flagged `rulesChanged` and its `recount` mark is queued, and
    /// the owner runs no deferred jobs) differs from the rebuild only in that room's `UnreadCounts`, which the recount
    /// replaces with its rebuild; the end-of-scenario audit, which compares what production compares after the
    /// recount, reports nothing.
    @Test(.timeLimit(.minutes(3)))
    func engineScenarioEndingWithAQueuedRecountLeavesThoseCountsToTheRecount() async throws {
        // Arrange
        let findings = ScenarioAuditFindings()
        let observed = RecountObservation()

        // Act
        try await ScenarioAudit.$reporting.withValue(.collecting(findings)) {
            try await EngineFixture.with { fixture in
                let bob = try await fixture.keyPeer("bob")
                let owner = try await fixture.acquire()
                let room = try await fixture.sharedRoom(with: bob, encrypted: false)
                let message = try await bob.sendText("unread", to: room)
                try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(message, in: room, snapshot) }
                try await fixture.muteRoom(room)
                try await owner.syncOnce { snapshot throws(StoreFailure) in try QueuedRecounts.rooms(in: snapshot).contains(.room(room)) }
                let raw = try await ProjectionAudit(registry: try ProjectionRegistry(owner.projections), readers: owner.readers).audit([.room(room)])
                await bob.stop()
                await owner.release()
                observed.keep(raw.mismatches.map(\.projection))
            }
        }

        // Assert
        #expect(observed.mismatches == [UnreadCounts.name])
        #expect(findings.all.isEmpty)
    }

    /// A store registered for the audit outside any scenario's scope is reported by its file, so a fixture that opens
    /// a store where nothing audits it fails its tests.
    @Test func storeRegisteredOutsideAnyScenarioIsReported() throws {
        // Arrange
        let findings = ScenarioAuditFindings()
        let store = StoreLocation(
            root: FabricPaths(root: try TestScratch.newFolder(named: "unscoped")), account: try AccountKey("0123456789abcdef0123456789abcdef"))

        // Act
        ScenarioAudit.$reporting.withValue(.collecting(findings)) {
            ScenarioAudit.register(store: store, sealing: TestSealingKey(), projections: [RoomListOrder()])
        }

        // Assert
        #expect(findings.all == [.outsideScenario(store.paths.store.lastPathComponent)])
    }

    /// Whether `finding` is the room list entry of `room`, which orders rooms by their counts and so differs from its
    /// rebuild whenever the counts do.
    private static func isRoomListOf(_ room: RoomId, _ finding: ScenarioAuditFinding) -> Bool {
        finding == .mismatch(projection: RoomListOrder.name, scope: .room(room), rows: .digestsOnly)
    }

    /// The stored and rebuilt rows `finding` carries when it is the unread counts mismatch of `room`.
    private static func unreadRows(of room: RoomId, _ finding: ScenarioAuditFinding) -> UnreadAuditRows? {
        guard case .mismatch(UnreadCounts.name, .room(room), .unreadCounts(let rows)) = finding else {
            return nil
        }
        return rows
    }
}

/// The room the scenario created, read after the scenario's scope has ended.
private final class RoomBox: Sendable {
    /// The rooms created so far (one).
    private let rooms = Mutex<[RoomId]>([])

    /// An empty box.
    init() {}

    /// Keeps `room`.
    func keep(_ room: RoomId) {
        rooms.withLock { $0.append(room) }
    }

    /// The room the scenario created, once it did.
    var room: RoomId? {
        rooms.withLock { $0.first }
    }
}

/// The projections a scenario's own audit of its room found differing before the scope ended.
private final class RecountObservation: Sendable {
    /// The projections, once recorded.
    private let recorded = Mutex<[ProjectionName]?>(nil)

    /// Nothing recorded.
    init() {}

    /// Keeps `projections`.
    func keep(_ projections: [ProjectionName]) {
        recorded.withLock { $0 = projections }
    }

    /// The recorded projections, once the scenario recorded them.
    var mismatches: [ProjectionName]? {
        recorded.withLock { $0 }
    }
}
