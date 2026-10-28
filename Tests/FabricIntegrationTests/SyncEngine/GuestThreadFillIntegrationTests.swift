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

/// A guest's thread gaps (DC 9.10 "Thread gaps"): `ThreadLoader`'s `roomMessages` route, the one a guest owner's lease
/// composes, against tuwunel with a nio peer writing the threads. The route sends no `/relations`: it closes a gap from
/// `main`'s stored rows when `main` holds the span and otherwise fills it through `/messages` pages of 100. Weaker
/// oracle for the guest token: the account here is a member, so tuwunel answers as it does for any `/messages`; the
/// guest token's own refusal of `/relations` is `guestTokenRequestsFollowTheModuleForEveryOperation`'s, and the route with
/// a guest token, through a guest owner's own controller, is `GuestThreadGapIntegrationTests`'.
@Suite(.scratchDirectory)
struct GuestThreadFillIntegrationTests {
    /// Bob posts 30 thread replies among 250 main messages while Alice's sync is limited; the thread-gap demand fills the
    /// gap through `/messages` in at least three pages, places every reply once in tuwunel's order with no other event
    /// of the pages in the thread, and sends no `/relations`. In a second room `main`'s own back-pagination covers the
    /// span first, and the demand then closes the thread gap from stored rows with no request.
    @Test(.engineGate(.shared), .reservedServerSlots(1), .timeLimit(.minutes(8)))
    func roomMessagesRouteClosesThreadGapsFromStoredRowsOrFillsThroughMessages() async throws {
        try await EngineFixture.with(suite: "guest-thread-fill") { fixture in
            // Arrange
            let bob = try await fixture.peer("bob")
            let owner = try await fixture.acquire()
            let pages = GuestThreadPages(fixture: fixture, owner: owner)
            let filled = try await GuestThreads.post(replies: 30, among: 250, by: bob, fixture: fixture, owner: owner)
            let covered = try await GuestThreads.post(replies: 5, among: 40, by: bob, fixture: fixture, owner: owner)
            try await GuestThreads.closeMainGaps(of: covered.room, pages: pages, owner: owner)
            try await fixture.net.proxy.resetCounters()

            // Act
            let first = await pages.controller.paginate(.threadGap(filled.gap, targetReplies: try VisibleItemTarget(500)))
            let messagesAfterFirst = try await GuestThreads.requests(containing: "/messages", fixture: fixture)
            let second = await pages.controller.paginate(.threadGap(covered.gap, targetReplies: try VisibleItemTarget(500)))
            let messagesAfterSecond = try await GuestThreads.requests(containing: "/messages", fixture: fixture)
            let relations = try await GuestThreads.requests(containing: "/relations", fixture: fixture)
            let filledOrder = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.threadOrder(of: filled.root, snapshot) }
            let coveredOrder = try await owner.read { snapshot throws(StoreFailure) in try EngineProbes.threadOrder(of: covered.root, snapshot) }
            let gapsLeft = try await owner.read { snapshot throws(StoreFailure) in
                try snapshot.query(GuestThreadGapsProbe.ofRoot, filled.root.rawValue) + snapshot.query(GuestThreadGapsProbe.ofRoot, covered.root.rawValue)
            }
            await bob.stop()
            await owner.release()

            // Assert
            #expect(GuestThreads.stop(of: first) == .gapClosed, "\(first)")
            #expect(GuestThreads.requests(of: first) >= 3)
            #expect(messagesAfterFirst == GuestThreads.requests(of: first))
            #expect(filledOrder == filled.replies.map(\.rawValue))
            #expect(GuestThreads.stop(of: second) == .gapClosed, "\(second)")
            #expect(GuestThreads.requests(of: second) == 0)
            #expect(messagesAfterSecond == messagesAfterFirst)
            #expect(coveredOrder == covered.replies.map(\.rawValue))
            #expect(relations == 0)
            #expect(gapsLeft.isEmpty)
        }
    }
}

/// A thread a peer wrote while the owner's sync was limited.
struct GuestThread: Sendable {
    /// The room.
    let room: RoomId
    /// The root.
    let root: EventId
    /// The replies, in the order tuwunel accepted them.
    let replies: [EventId]
    /// The thread gap the limited sync left.
    let gap: ThreadGapID
}

/// The steps of the guest thread scenarios.
enum GuestThreads {
    /// A new room where `peer` posts a root the owner stores, then `count` messages among which `replies` are thread
    /// replies spread evenly, and the owner syncs once more (limited), leaving one thread gap.
    static func post(replies: Int, among count: Int, by peer: NioPeer, fixture: EngineFixture, owner: EngineOwner) async throws -> GuestThread {
        let room = try await fixture.sharedRoom(with: peer, encrypted: false)
        let root = try await peer.sendText("root", to: room)
        try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(root, in: room, snapshot) }
        var sent: [EventId] = []
        var last = root
        let spacing = max(1, count / max(1, replies))
        for index in 0..<(count + replies) {
            if sent.count < replies, index % (spacing + 1) == spacing {
                last = try await peer.sendThreadReply("reply \(sent.count)", root: root, to: room)
                sent.append(last)
            } else {
                last = try await peer.sendText("main \(index)", to: room)
            }
        }
        let newest = last
        try await owner.syncOnce { snapshot throws(StoreFailure) in try EngineProbes.placed(newest, in: room, snapshot) }
        let gaps = try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(GuestThreadGapsProbe.ofRoot, root.rawValue) }
        return GuestThread(room: room, root: root, replies: sent, gap: try ThreadGapID(try #require(gaps.first)))
    }

    /// Back-paginates `room`'s main sequence until it holds no gap.
    static func closeMainGaps(of room: RoomId, pages: GuestThreadPages, owner: EngineOwner) async throws {
        for _ in 0..<20 {
            let gaps = try await owner.read { snapshot throws(StoreFailure) in try snapshot.query(GuestMainGapsProbe.ofRoom, room.rawValue) }
            guard let raw = gaps.first else {
                return
            }
            _ = await pages.controller.paginate(.visibleGap(try GapID(raw), targetVisibleItems: try VisibleItemTarget(500)))
        }
    }

    /// The requests the proxy forwarded whose path contains `fragment`.
    static func requests(containing fragment: String, fixture: EngineFixture) async throws -> Int {
        try await fixture.net.proxy.counters().requests.filter { ($0.key.removingPercentEncoding ?? $0.key).contains(fragment) }.values.reduce(0, +)
    }

    /// Why a paged result stopped.
    static func stop(of result: PaginationResult) -> PaginationStop? {
        guard case .paged(let report) = result else {
            return nil
        }
        return report.stop
    }

    /// The requests a paged result sent.
    static func requests(of result: PaginationResult) -> Int {
        guard case .paged(let report) = result else {
            return -1
        }
        return report.requests
    }
}

/// The pagination controller over the owner's writer with a guest owner's thread loader (`roomMessages`).
struct GuestThreadPages: Sendable {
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
        let threads = ThreadLoader(
            sender: sender, account: account, readers: owner.readers, writer: owner.writer, settlement: settlement, time: time, route: .roomMessages)
        controller = PaginationController(exchange: exchange, readers: owner.readers, focus: focus, threads: threads)
    }
}

/// A thread's gaps.
private enum GuestThreadGapsProbe: StoreQuery {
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

/// A room's main gaps, newest first.
private enum GuestMainGapsProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// A gap's ID.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ti.gap_id FROM timeline_item AS ti JOIN timeline_sequence AS ts ON ts.sequence_id = ti.sequence_id
        JOIN room_ref AS r ON r.room_nid = ts.room_nid
        WHERE r.room_id = ?1 AND ts.role = 1 AND ti.kind = 2 ORDER BY ti.order_key DESC
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
