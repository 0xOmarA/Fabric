import FabricAPI
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// A guest's thread gaps (DC 9.10 "Thread gaps", 7.4) with a guest token: the guest owner's own pagination controller
/// (`AccountRuntime.paginationController`, the one the app's timelines keep), whose thread route a guest owner composes
/// as `roomMessages`, against tuwunel behind `guest_strict` with a nio peer writing the threads.
@Suite(.serialized, .scratchDirectory, .reservedServerSlots(1), .timeLimit(.minutes(10)))
struct GuestThreadGapIntegrationTests {
    /// nio posts 30 thread replies among 250 main messages while the guest is not running, so its next sync is limited.
    /// The guest owner's own notification gap fill (PN 1.7.7) pages `main`'s gap at once, which would hold the thread's
    /// span before the thread is opened; the proxy refuses those pages in the first two rooms (403, so the main gaps end
    /// `unavailable`) and forwards everything once they did. Opening the thread there, the thread-gap demand fills the
    /// gap through `/messages` pages of 100, places every reply once in tuwunel's order
    /// and keeps no other event of the pages in the thread. In a span of 1,500 events the demand stops after 10 requests
    /// (`budgetSpent`) with the gap still there, and the next demand continues from its moved newer side (no page is asked
    /// twice) and closes it. In a third room `main`'s own back-pagination covers the span first, and the demand then
    /// closes the gap from stored rows with no request. The proxy's log for the guest token has no `/relations` or
    /// `/threads`, every `/messages` it holds is one the demands counted, and `guest_strict` refused nothing.
    @Test func guestThreadGapsCloseFromStoredRowsOrFillThroughMessages() async throws {
        try await GuestScenario.with(InstanceVariant(suite: "guests", guests: .allowed)) { scenario in
            // Arrange
            let member = try await scenario.instance.registerUser(prefix: "host")
            let nio = try await NioPeer.start(account: member, homeserver: scenario.instance.baseURL)
            let first = try await GuestRun.start(scenario)
            let rooms = GuestThreadRooms(
                filled: try await GuestRooms.joinOne(first, member: member), long: try await GuestRooms.joinOne(first, member: member),
                covered: try await GuestRooms.joinOne(first, member: member))
            let roots = GuestThreadRoots(
                filled: try await nio.sendText("root", to: rooms.filled), long: try await nio.sendText("root", to: rooms.long),
                covered: try await nio.sendText("root", to: rooms.covered))
            try await GuestPositions.waitUntilPlaced([roots.filled, roots.long, roots.covered], of: first)
            let refusedFills = try await scenario.proxy.addRule(
                ProxyMatch(method: .get, path: GuestThreadPosting.messagesPath(of: [rooms.filled, rooms.long]), token: first.tokenText),
                .replace(ReplacementResponse(status: 403, body: .json(["errcode": "M_FORBIDDEN", "error": "not visible"])), forward: .never))
            await first.stop()
            let filledReplies = try await GuestThreadPosting.post(replies: 30, among: 250, root: roots.filled, in: rooms.filled, by: nio)
            let longReplies = try await GuestThreadPosting.post(replies: 15, among: 1_500, root: roots.long, in: rooms.long, by: nio)
            let coveredReplies = try await GuestThreadPosting.post(replies: 5, among: 40, root: roots.covered, in: rooms.covered, by: nio)
            let run = try await GuestRun.relaunch(first)
            let gaps = try await GuestThreadPosting.waitForGaps(of: [roots.filled, roots.long, roots.covered], run: run)
            try await GuestThreadPosting.waitUntilMainGapsUnavailable(in: [rooms.filled, rooms.long], run: run)
            try await scenario.proxy.removeRule(refusedFills)
            let owner = try await scenario.owner(of: run.account, in: run.runtime)
            let controller = owner.paginationController(sender: scenario.coordinator, time: .system)
            try await GuestThreadPosting.closeMainGaps(of: rooms.covered, controller: controller, run: run)
            let mark = try await scenario.proxy.logMark()
            let target = try VisibleItemTarget(500)

            // Act
            let filled = await controller.paginate(.threadGap(gaps[0], targetReplies: target))
            let longFirst = await controller.paginate(.threadGap(gaps[1], targetReplies: target))
            let longGapsAfterFirst = try await GuestThreadPosting.gaps(of: roots.long, run: run)
            let longFirstPages = try await GuestThreadPosting.messages(since: mark, room: rooms.long, run: run)
            let longGap = longGapsAfterFirst.first.flatMap { try? ThreadGapID($0) }
            let longSecond: PaginationResult? = if let longGap { await controller.paginate(.threadGap(longGap, targetReplies: target)) } else { nil }
            let covered = await controller.paginate(.threadGap(gaps[2], targetReplies: target))
            let log = try await scenario.proxy.log(since: mark).filter { $0.accessToken == run.tokenText }
            let longPages = try await GuestThreadPosting.messages(since: mark, room: rooms.long, run: run)
            let orders = try await GuestThreadPosting.orders(of: [roots.filled, roots.long, roots.covered], run: run)
            let gapsLeft = try await GuestThreadPosting.gaps(of: roots.filled, run: run) + GuestThreadPosting.gaps(of: roots.long, run: run)
                + GuestThreadPosting.gaps(of: roots.covered, run: run)
            let forbidden = try await scenario.proxy.guestState().forbidden
            await nio.stop()
            await run.stop()

            // Assert
            #expect(GuestThreadPosting.stop(of: filled) == .gapClosed, "\(filled)")
            #expect(GuestThreadPosting.requests(of: filled) >= 3)
            #expect(orders[0] == filledReplies.map(\.rawValue))
            #expect(GuestThreadPosting.stop(of: longFirst) == .budgetSpent, "\(longFirst)")
            #expect(GuestThreadPosting.requests(of: longFirst) == 10)
            #expect(longGapsAfterFirst.count == 1, "\(longFirst)")
            #expect(longFirstPages.count == 10)
            #expect(longSecond.flatMap(GuestThreadPosting.stop(of:)) == .gapClosed, "\(String(describing: longSecond))")
            #expect(Set(longPages.compactMap { $0.query["from"] }).count == longPages.count, "a page was asked twice: \(longPages.map(\.query))")
            #expect(longPages.count == 10 + (longSecond.map(GuestThreadPosting.requests(of:)) ?? 0))
            #expect(orders[1] == longReplies.map(\.rawValue))
            #expect(GuestThreadPosting.stop(of: covered) == .gapClosed, "\(covered)")
            #expect(GuestThreadPosting.requests(of: covered) == 0)
            #expect(orders[2] == coveredReplies.map(\.rawValue))
            #expect(gapsLeft.isEmpty)
            let messages = log.filter { $0.path.hasSuffix("/messages") }
            #expect(
                messages.count == GuestThreadPosting.requests(of: filled) + GuestThreadPosting.requests(of: longFirst)
                    + (longSecond.map(GuestThreadPosting.requests(of:)) ?? 0))
            #expect(log.filter { $0.path.contains("/relations/") || $0.path.hasSuffix("/threads") }.isEmpty)
            #expect(forbidden == 0)
        }
    }
}

/// The three rooms of the thread scenario.
struct GuestThreadRooms: Sendable {
    /// Filled through `/messages` in one demand.
    let filled: RoomId
    /// A span of 1,500 events: two demands.
    let long: RoomId
    /// Covered by `main` first: closed from stored rows.
    let covered: RoomId
}

/// The roots of the three rooms' threads.
struct GuestThreadRoots: Sendable {
    /// The filled room's.
    let filled: EventId
    /// The long room's.
    let long: EventId
    /// The covered room's.
    let covered: EventId
}

/// The steps of the guest thread scenario.
enum GuestThreadPosting {
    /// nio posts `count` main messages in `room` among which `replies` thread replies of `root` are spread evenly, the
    /// last event a reply (so the guest's limited sync brings one and leaves the thread a gap); the replies in order.
    static func post(replies: Int, among count: Int, root: EventId, in room: RoomId, by nio: NioPeer) async throws -> [EventId] {
        var sent: [EventId] = []
        let spacing = max(1, count / replies)
        for index in 0..<count {
            if index % spacing == spacing - 1, sent.count < replies - 1 {
                sent.append(try await nio.sendThreadReply("reply \(sent.count)", root: root, to: room))
            } else {
                try await nio.sendText("main \(index)", to: room)
            }
        }
        sent.append(try await nio.sendThreadReply("reply \(sent.count)", root: root, to: room))
        return sent
    }

    /// Waits until each root's thread holds a gap in the guest's store; the first gap of each, in order.
    static func waitForGaps(of roots: [EventId], run: GuestRun) async throws -> [ThreadGapID] {
        try await eventuallyFinds("the guest's limited sync left each thread a gap", timeout: .seconds(90)) {
            var found: [ThreadGapID] = []
            for root in roots {
                guard let gap = try await gaps(of: root, run: run).first else {
                    return nil
                }
                found.append(try ThreadGapID(gap))
            }
            return found
        }
    }

    /// The thread gaps of `root` in the guest's store.
    static func gaps(of root: EventId, run: GuestRun) async throws -> [Int64] {
        let readers = try run.scenario.readers(of: run.account)
        return try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(GuestThreadGapProbe.ofRoot, root.rawValue) }.value
    }

    /// The thread order of each root in the guest's store.
    static func orders(of roots: [EventId], run: GuestRun) async throws -> [[String]] {
        let readers = try run.scenario.readers(of: run.account)
        return try await readers.read { snapshot throws(StoreFailure) in
            var orders: [[String]] = []
            for root in roots {
                orders.append(try EngineProbes.threadOrder(of: root, snapshot))
            }
            return orders
        }.value
    }

    /// Back-paginates `room`'s main sequence through `controller` until it holds no gap.
    static func closeMainGaps(of room: RoomId, controller: PaginationController, run: GuestRun) async throws {
        let readers = try run.scenario.readers(of: run.account)
        for _ in 0..<20 {
            let gaps = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(GuestMainGapProbe.ofRoom, room.rawValue) }.value
            guard let raw = gaps.first else {
                return
            }
            _ = await controller.paginate(.visibleGap(try GapID(raw), targetVisibleItems: try VisibleItemTarget(500)))
        }
    }

    /// A proxy path pattern for the `/messages` of `rooms`, encoded or not (a room ID's local part is alphanumeric).
    static func messagesPath(of rooms: [RoomId]) -> String {
        let locals = rooms.map { room in String(room.rawValue.dropFirst().prefix { $0 != ":" }) }
        return "^/_matrix/client/v3/rooms/[^/]*(" + locals.joined(separator: "|") + ")[^/]*/messages$"
    }

    /// Waits until every `main` gap of `rooms` in the guest's store is `unavailable` (`GapFill` 3), at least one each.
    static func waitUntilMainGapsUnavailable(in rooms: [RoomId], run: GuestRun) async throws {
        let readers = try run.scenario.readers(of: run.account)
        _ = try await eventuallyFinds("the refused gap fills left the main gaps unavailable", timeout: .seconds(90)) {
            for room in rooms {
                let fills = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(GuestMainGapFillProbe.ofRoom, room.rawValue) }.value
                guard !fills.isEmpty, fills.allSatisfy({ $0 == 3 }) else {
                    return nil as Bool?
                }
            }
            return true
        }
    }

    /// The guest's `/messages` requests in `room` since `mark`.
    static func messages(since mark: Int, room: RoomId, run: GuestRun) async throws -> [ProxyLogEntry] {
        try await run.scenario.proxy.log(since: mark).filter {
            $0.accessToken == run.tokenText && ($0.path.removingPercentEncoding ?? $0.path).hasSuffix("/rooms/\(room.rawValue)/messages")
        }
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

/// A thread's gaps.
private enum GuestThreadGapProbe: StoreQuery {
    /// By the root's event ID.
    case ofRoot

    /// The root's event ID.
    typealias Bindings = String
    /// A gap's ID.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT g.gap_id FROM thread_gap AS g JOIN event_ref AS er ON er.event_nid = g.root_nid WHERE er.event_id = ?1 ORDER BY g.gap_id"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A room's main gaps, newest first.
private enum GuestMainGapProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// A gap's ID.
    typealias Row = Int64

    /// The SQL: role 1 is `main`, kind 2 a gap item.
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

/// The fill states of a room's main gaps.
private enum GuestMainGapFillProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// `timeline_gap.fill`.
    typealias Row = Int64

    /// The SQL: role 1 is `main`.
    var sql: StaticString {
        """
        SELECT g.fill FROM timeline_gap AS g JOIN timeline_sequence AS ts ON ts.sequence_id = g.sequence_id
        JOIN room_ref AS r ON r.room_nid = ts.room_nid WHERE r.room_id = ?1 AND ts.role = 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
