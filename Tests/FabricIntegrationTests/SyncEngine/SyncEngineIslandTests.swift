import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// A permalink opened while the stream's response is held (DC 7.3, 7.5; C44; attack R2-INTEGRITY-01). The oracle is
/// tuwunel's `/messages` order.
@Suite(.scratchDirectory)
struct SyncEngineIslandTests {
    /// C44: while the proxy holds the response that carries fifteen fresh messages, a permalink to the newest one
    /// becomes an island with more than ten unknown predecessors; once the response is released, the island is spliced
    /// into main at the live end: every message is in main exactly once, in tuwunel's order, no island is left, and no
    /// two neighbouring events of main skip a server event without a gap between them (no gapless hole).
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(4)))
    func heldSyncPermalinkIslandIsSplicedIntoMain() async throws {
        try await EngineFixture.with(suite: "w61-island") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let owner = try await fixture.acquire()
            let room = try await fixture.sharedRoom(with: bob, encrypted: false)
            let before = try await bob.sendText("before the hold", to: room)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(before, in: room, snapshot) }
            var fresh: [EventId] = []
            for index in 0..<15 {
                fresh.append(try await bob.sendText("fresh \(index)", to: room))
            }
            let newest = try #require(fresh.last)
            try await fixture.net.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .present), .hold(name: "held", until: .release), times: 1)
            let stop = SyncStopSwitch()
            let task = owner.start(owner.parts(), stop: stop)
            try await eventually("the proxy holds the response", timeout: .seconds(45)) { try await fixture.net.proxy.pending().holds.contains("held") }
            let loader = ContextLoader(
                sender: fixture.net.coordinator, account: fixture.net.account, readers: owner.readers, writer: owner.writer,
                settlement: FetchedEventSettlement(account: fixture.alice, payloads: NoStoredPayloads()), time: .system)
            _ = await loader.focus(on: newest, in: room, trace: .random())
            let island = try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(StoredItemsQuery.ofRoom, room.rawValue) }

            // Act
            try await fixture.net.proxy.release(name: "held")
            try await eventually("the held response is applied", timeout: .seconds(45)) {
                try await owner.read { snapshot throws(StoreFailure) in
                    let rows = try snapshot.query(StoredItemsQuery.ofRoom, room.rawValue)
                    return StoredOrder(rows: rows).islands.isEmpty && StoredOrder(rows: rows).mainEvents.contains(newest.rawValue)
                }
            }
            stop.request(.terminating)
            _ = try await task.value
            let order = StoredOrder(rows: try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(StoredItemsQuery.ofRoom, room.rawValue) })
            let server = try await fixture.serverOrder(of: room)
            await bob.stop()

            // Assert
            let islandEvents = StoredOrder(rows: island).islands.flatMap { $0.filter { $0.hasPrefix("$") } }
            #expect(islandEvents.count > 10)
            #expect(order.islands.isEmpty)
            let tail = Array(order.mainEvents.drop { $0 != before.rawValue })
            #expect(tail == [before.rawValue] + fresh.map(\.rawValue))
            #expect(Set(order.mainEvents).count == order.mainEvents.count)
            #expect(Array(server.suffix(16)) == [before.rawValue] + fresh.map(\.rawValue))
            #expect(GaplessHoles.in(order.main, server: server).isEmpty)
            await owner.release()
        }
    }
}

/// Holes of main without a gap.
enum GaplessHoles {
    /// The neighbouring events of `main` (items oldest first, gaps as `gap:` items) between which `server` (the
    /// server's event order) has events main lacks, with no gap item between them.
    static func `in`(_ main: [String], server: [String]) -> [String] {
        let rank = Dictionary(server.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        var holes: [String] = []
        var previous: String?
        var gapSincePrevious = false
        for item in main {
            if item.hasPrefix("gap:") || item.hasPrefix("boundary:") {
                gapSincePrevious = true
                continue
            }
            if let earlier = previous, let from = rank[earlier], let to = rank[item], to > from + 1, !gapSincePrevious {
                holes.append("\(earlier) -> \(item)")
            }
            previous = item
            gapSincePrevious = false
        }
        return holes
    }
}
