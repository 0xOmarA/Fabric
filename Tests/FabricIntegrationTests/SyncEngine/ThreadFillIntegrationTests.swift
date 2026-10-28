import FabricAPI
import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// Thread gaps filled outside the stream against tuwunel (DC 8.5 "Filling"; relations.yaml): the pagination controller's
/// thread-gap demand, wired as the lease wires them, over the real
/// coordinator and the fault proxy. Bob, a nio peer, writes the threads; the oracle is the order in which tuwunel accepted
/// his replies.
@Suite(.scratchDirectory)
struct ThreadFillIntegrationTests {
    /// Bob posts 70 replies to a root Alice stored; her next sync is limited to 20 events, so the thread, new to her store,
    /// gets a thread gap from that sync's `next_batch` before the newest replies. A thread-gap demand fills it through
    /// `/relations` with the sync token as `from`, in more than one page, and the thread then holds every reply once, in
    /// tuwunel's order, with no gap left.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(5)))
    func threadGapIsFilledWithEveryReplyNioSentInOrder() async throws {
        try await EngineFixture.with(suite: "fix-thread-fill") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let owner = try await fixture.acquire()
            let room = try await fixture.sharedRoom(with: bob, encrypted: false)
            let root = try await bob.sendText("root", to: room)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(root, in: room, snapshot) }
            var replies: [EventId] = []
            for index in 0..<70 {
                replies.append(try await bob.sendThreadReply("reply \(index)", root: root, to: room))
            }
            let last = try #require(replies.last)
            try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(last, in: room, snapshot) }
            let before = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.threadOrder(of: root, snapshot) }
            let gaps = try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(ThreadGapsProbe.ofRoot, root.rawValue) }
            let gap = try ThreadGapID(try #require(gaps.first))
            let pages = ThreadPages(fixture: fixture, owner: owner)
            try await fixture.net.proxy.resetCounters()

            // Act
            let result = await pages.controller.paginate(.threadGap(gap, targetReplies: try VisibleItemTarget(500)))
            let order = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.threadOrder(of: root, snapshot) }
            let remaining = try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(ThreadGapsProbe.ofRoot, root.rawValue) }
            let relationRequests = try await fixture.net.proxy.counters().requests
                .filter { ($0.key.removingPercentEncoding ?? $0.key).contains("/relations/\(root.rawValue)/m.thread") }.values.reduce(0, +)
            await bob.stop()

            // Assert
            #expect(gaps.count == 1)
            #expect(before.count < 70)
            #expect(before == replies.suffix(before.count).map(\.rawValue))
            guard case .paged(let report) = result else {
                Issue.record("not paged: \(result)")
                await owner.release()
                return
            }
            #expect(report.stop == .gapClosed)
            #expect(report.placed == 70 - before.count)
            #expect(report.requests >= 2)
            #expect(relationRequests == report.requests)
            #expect(order == replies.map(\.rawValue))
            #expect(remaining.isEmpty)
            await owner.release()
        }
    }
}

/// The pagination controller over the owner's writer, as `AccountRuntime.paginationController` wires it: the page
/// exchange, the context loader and the thread loader share one settlement that decrypts through the owner's service.
private struct ThreadPages: Sendable {
    /// The controller.
    let controller: PaginationController

    /// A controller over `owner` against `fixture`'s server.
    init(fixture: EngineFixture, owner: EngineOwner) {
        let settlement = FetchedEventSettlement(account: fixture.alice, payloads: DecryptionPayloads(decryption: owner.crypto.decryption))
        let time = fixture.net.clocks.timeSource
        let sender = fixture.net.coordinator
        let account = fixture.net.account
        let exchange = PageExchange(
            sender: sender, account: account, writer: owner.writer, settlement: settlement, anomalies: RoomAnomalies(kinds: owner.kinds), time: time)
        let focus = ContextLoader(sender: sender, account: account, readers: owner.readers, writer: owner.writer, settlement: settlement, time: time)
        let threads = ThreadLoader(sender: sender, account: account, readers: owner.readers, writer: owner.writer, settlement: settlement, time: time)
        controller = PaginationController(exchange: exchange, readers: owner.readers, focus: focus, threads: threads)
    }
}

/// A thread's gaps.
private enum ThreadGapsProbe: StoreQuery {
    /// By the root's event ID.
    case ofRoot

    /// The root's event ID.
    typealias Bindings = String
    /// A gap's rowid.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT g.gap_id FROM thread_gap AS g JOIN event_ref AS er ON er.event_nid = g.root_nid WHERE er.event_id = ?1 ORDER BY g.gap_id"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
