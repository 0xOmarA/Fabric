import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Testing

/// A guest's thread gaps (DC 9.10 "Thread gaps", 7.4): a guest owner composes its thread route as `roomMessages`, so a
/// thread's gap fills through `/messages` pages with the guest's token and never through `/relations` or `/threads`,
/// which a guest may not call. Bob writes a thread among main messages while the guest is not running, so its next
/// sync is limited and leaves the thread a gap; the guest owner's own pagination controller (the one the app's
/// timelines keep) closes it. Every read follows a settle; no clock moves; the `/messages` pages are the model's.
///
/// `/relations` and `/threads` answer 403 `M_GUEST_ACCESS_FORBIDDEN`, as a server answers a guest's call of an
/// operation not on its list. The owner's notification gap fill (PN 1.7.7) pages `main`'s gap at once after the relaunch, which would hold the
/// thread's span before the thread is opened; where a test needs the span left to the thread, the server refuses
/// those pages (403) until the fill ended `unavailable`, then serves every page again.
@Suite(.scratchDirectory)
struct GuestThreadGapTests {
    /// In an encrypted room Bob writes 30 thread replies among 250 main messages. Opening the thread, the demand fills
    /// the gap through at least three `/messages` pages, places every reply once in the server's order and decrypts
    /// each, and no gap is left. Every `/messages` the guest sent is one the demand counted, none is `/relations` or
    /// `/threads`, and every request is on the spec's guest list for v1.19.
    @Test func anEncryptedThreadGapFillsThroughMessagesAndEveryReplyDecryptsInServerOrder() async throws {
        // Arrange
        let scene = try await GuestThreadScene.start(room: .encrypted, replies: 30, among: 250, mainFill: .refused)
        let start = scene.world.server.exchanges.count

        // Act
        let result = await scene.controller.paginate(.threadGap(scene.gap, targetReplies: try VisibleItemTarget(500)))
        let order = try await scene.order()
        let bodies = try await scene.bodies(of: scene.replies)
        let gapsLeft = try await scene.gaps()
        let requests = scene.world.guestRequests(from: start)
        await scene.end()
        let unlisted = try GuestRequestJudge.unlisted(requests, advertising: SpecVersion(major: 1, minor: 19))

        // Assert
        #expect(GuestThreadScene.stop(of: result) == .gapClosed, "\(result)")
        #expect(GuestThreadScene.requests(of: result) >= 3)
        #expect(order == scene.replies)
        #expect(bodies == scene.replies.indices.map { "reply \($0)" })
        #expect(gapsLeft == [])
        #expect(scene.messagePages(in: requests).count == GuestThreadScene.requests(of: result))
        #expect(GuestThreadScene.relationReads(in: requests) == [])
        #expect(unlisted == [])
    }

    /// Bob writes 15 thread replies among 1,500 main messages. The first demand stops after exactly 10 `/messages`
    /// requests (`budgetSpent`) with one gap left; the next demand continues from the gap's moved newer side, so no page
    /// is asked from the same `from` twice, and closes it. Every reply is placed once in the server's order.
    @Test func aLongThreadGapStopsAfterTenRequestsAndTheNextDemandContinuesWhereItStopped() async throws {
        // Arrange
        let scene = try await GuestThreadScene.start(room: .plain, replies: 15, among: 1_500, mainFill: .refused)
        let start = scene.world.server.exchanges.count
        let target = try VisibleItemTarget(500)

        // Act
        let first = await scene.controller.paginate(.threadGap(scene.gap, targetReplies: target))
        let gapsAfterFirst = try await scene.gaps()
        let firstPages = scene.messagePages(in: scene.world.guestRequests(from: start)).count
        let second: PaginationResult? =
            if let left = gapsAfterFirst.first { await scene.controller.paginate(.threadGap(try ThreadGapID(left), targetReplies: target)) } else { nil }
        let order = try await scene.order()
        let gapsLeft = try await scene.gaps()
        let pages = scene.messagePages(in: scene.world.guestRequests(from: start))
        await scene.end()

        // Assert
        #expect(GuestThreadScene.stop(of: first) == .budgetSpent, "\(first)")
        #expect(GuestThreadScene.requests(of: first) == 10)
        #expect(gapsAfterFirst.count == 1)
        #expect(firstPages == 10)
        #expect(second.flatMap(GuestThreadScene.stop(of:)) == .gapClosed, "\(String(describing: second))")
        #expect(Set(pages.compactMap { $0.query.first { $0.name == "from" }?.value }).count == pages.count)
        #expect(pages.count == 10 + (second.map(GuestThreadScene.requests(of:)) ?? 0))
        #expect(order == scene.replies)
        #expect(gapsLeft == [])
    }

    /// Bob writes 5 thread replies among 40 main messages, and `main`'s own back-pagination covers the span first. The
    /// thread's demand then closes the gap from the stored rows without a request, with every reply in order.
    @Test func aThreadGapMainAlreadyCoveredClosesFromStoredRowsWithoutARequest() async throws {
        // Arrange
        let scene = try await GuestThreadScene.start(room: .plain, replies: 5, among: 40, mainFill: .served)
        try await scene.closeMainGaps()
        let start = scene.world.server.exchanges.count

        // Act
        let result = await scene.controller.paginate(.threadGap(scene.gap, targetReplies: try VisibleItemTarget(500)))
        let order = try await scene.order()
        let gapsLeft = try await scene.gaps()
        let requests = scene.world.guestRequests(from: start)
        await scene.end()

        // Assert
        #expect(GuestThreadScene.stop(of: result) == .gapClosed, "\(result)")
        #expect(GuestThreadScene.requests(of: result) == 0)
        #expect(scene.messagePages(in: requests) == [])
        #expect(order == scene.replies)
        #expect(gapsLeft == [])
    }
}

/// A guest whose thread in Bob's room was written while the guest was not running: relaunched, its limited sync left
/// the thread a gap.
struct GuestThreadScene: Sendable {
    /// Whether the server serves the owner's `main` gap fill after the relaunch.
    enum MainFill: Sendable {
        /// Refused (403) until the fill ended, so the span stays the thread's to fill.
        case refused
        /// Served.
        case served
    }

    /// The world.
    let world: GuestWorld
    /// The guest's runtime after the relaunch.
    let launch: GuestLaunch
    /// The room.
    let room: RoomId
    /// The thread's root.
    let root: EventId
    /// Bob's replies, in the order he sent them.
    let replies: [EventId]
    /// The thread's gap after the relaunch.
    let gap: ThreadGapID
    /// The guest owner's pagination controller.
    let controller: PaginationController

    /// Bob makes a room of `kind` the guest joins and writes a root the guest places; with the guest not running he
    /// writes `count` main messages among which `replies` replies of the root are spread evenly, the last event a
    /// reply; the guest is launched again with the owner's `main` gap fill as `mainFill` says.
    static func start(room kind: GuestChat.RoomKind, replies: Int, among count: Int, mainFill: MainFill) async throws -> GuestThreadScene {
        let chat = try await GuestChat.start(role: .app, rooms: [kind])
        let room = chat.rooms[0]
        let root = try await chat.bob.send(text: "root", in: room)
        await chat.world.time.settle()
        await chat.launch.quit()
        let sent = try await post(replies: replies, among: count, root: root, in: room, by: chat.bob)
        let fill = RequestPattern(.get, "/_matrix/client/v3/rooms/\(GuestWorld.segment(room))/messages")
        if case .refused = mainFill {
            chat.world.server.answerAlways(fill, with: .response(.matrixError(status: 403, errcode: "M_FORBIDDEN", message: "not visible")))
        }
        for read in GuestThreadScene.relationRoutes(of: room) {
            chat.world.server.answerAlways(
                read, with: .response(.matrixError(status: 403, errcode: "M_GUEST_ACCESS_FORBIDDEN", message: "Guest access not allowed")))
        }
        let launch = try await chat.world.launch()
        chat.world.server.stopAnswering(fill)
        let owner = try await launch.owner()
        let gaps = try await owner.readers.read { snapshot throws(StoreFailure) in try snapshot.query(GuestThreadProbe.gaps, root.rawValue) }.value
        guard let first = gaps.first else {
            throw GuestThreadSceneError.noThreadGap
        }
        let controller = owner.paginationController(sender: chat.world.server.sender(time: chat.world.time.timeSource), time: chat.world.time.timeSource)
        return GuestThreadScene(
            world: chat.world, launch: launch, room: room, root: root, replies: sent, gap: try ThreadGapID(first), controller: controller)
    }

    /// The relation and thread-list reads of `room`, which the model does not serve: the scene answers them as a server
    /// answers a guest's call of an operation not on its list (403 `M_GUEST_ACCESS_FORBIDDEN`), so a guest owner that
    /// asked for one ends its demand at once instead of waiting for an answer that never comes.
    static func relationRoutes(of room: RoomId) -> [RequestPattern] {
        let rooms = "/_matrix/client/v1/rooms/\(GuestWorld.segment(room))"
        return [RequestPattern(.get, pathPrefix: rooms + "/relations/"), RequestPattern(.get, rooms + "/threads")]
    }

    /// Bob sends `count` main messages in `room` among which `replies` thread replies of `root` are spread evenly, the
    /// last event a reply; the replies in order.
    private static func post(replies: Int, among count: Int, root: EventId, in room: RoomId, by bob: InProcessPeer) async throws -> [EventId] {
        var sent: [EventId] = []
        let spacing = max(1, count / replies)
        let relation: JSONValue = ["rel_type": "m.thread", "event_id": .string(root.rawValue)]
        for index in 0..<count {
            if index % spacing == spacing - 1, sent.count < replies - 1 {
                sent.append(try await bob.send(["msgtype": "m.text", "body": .string("reply \(sent.count)"), "m.relates_to": relation], type: "m.room.message", in: room))
            } else {
                try await bob.send(text: "main \(index)", in: room)
            }
        }
        sent.append(try await bob.send(["msgtype": "m.text", "body": .string("reply \(sent.count)"), "m.relates_to": relation], type: "m.room.message", in: room))
        return sent
    }

    /// The thread's gaps in the guest's store.
    func gaps() async throws -> [Int64] {
        let root = root
        return try await launch.owner().readers.read { snapshot throws(StoreFailure) in try snapshot.query(GuestThreadProbe.gaps, root.rawValue) }.value
    }

    /// The thread's events in thread order in the guest's store.
    func order() async throws -> [EventId] {
        let root = root
        let ids = try await launch.owner().readers.read { snapshot throws(StoreFailure) in try snapshot.query(GuestThreadOrderProbe.events, root.rawValue) }.value
        return try ids.map { try EventId($0) }
    }

    /// The decrypted body of each of `events` in the guest's store, nil where it holds none.
    func bodies(of events: [EventId]) async throws -> [String?] {
        var bodies: [String?] = []
        for event in events {
            bodies.append(try await GuestSessionRequestsTests.body(of: event, in: launch))
        }
        return bodies
    }

    /// Back-paginates the room's `main` sequence through the controller until it holds no gap, at most 20 demands.
    func closeMainGaps() async throws {
        let room = room
        for _ in 0..<20 {
            let gaps = try await launch.owner().readers.read { snapshot throws(StoreFailure) in try snapshot.query(GuestThreadProbe.mainGaps, room.rawValue) }.value
            guard let newest = gaps.first else {
                return
            }
            _ = await controller.paginate(.visibleGap(try GapID(newest), targetVisibleItems: try VisibleItemTarget(500)))
        }
    }

    /// The `/messages` requests of the room among `requests`.
    func messagePages(in requests: [ServerRequest]) -> [ServerRequest] {
        requests.filter { $0.method == .get && $0.path == "/_matrix/client/v3/rooms/\(GuestWorld.segment(room))/messages" }
    }

    /// The paths of `requests` that read relations or the thread list, which a guest may not call.
    static func relationReads(in requests: [ServerRequest]) -> [String] {
        requests.filter { $0.path.contains("/relations/") || $0.path.hasSuffix("/threads") }.map(\.path)
    }

    /// Why a paged result stopped; nil when it did not page.
    static func stop(of result: PaginationResult) -> PaginationStop? {
        guard case .paged(let report) = result else {
            return nil
        }
        return report.stop
    }

    /// The requests a paged result sent; -1 when it did not page.
    static func requests(of result: PaginationResult) -> Int {
        guard case .paged(let report) = result else {
            return -1
        }
        return report.requests
    }

    /// Quits the runtime and stops the server.
    func end() async {
        await launch.quit()
        world.server.shutDown()
    }
}

/// Why a thread scene could not be set up.
enum GuestThreadSceneError: Error, Equatable {
    /// The relaunched guest's store holds no gap in the thread.
    case noThreadGap
}

/// Reads of a guest's thread and `main` gaps.
private enum GuestThreadProbe: StoreQuery {
    /// A thread's gaps, by the root's event ID.
    case gaps
    /// A room's `main` gaps, newest first, by room ID.
    case mainGaps

    /// The root's event ID or the room ID.
    typealias Bindings = String
    /// A gap ID.
    typealias Row = Int64

    /// The SQL: `timeline_sequence.role` 1 is `main` and `timeline_item.kind` 2 a gap.
    var sql: StaticString {
        switch self {
        case .gaps:
            "SELECT g.gap_id FROM thread_gap AS g JOIN event_ref AS er ON er.event_nid = g.root_nid WHERE er.event_id = ?1 ORDER BY g.gap_id"
        case .mainGaps:
            """
            SELECT ti.gap_id FROM timeline_item AS ti JOIN timeline_sequence AS ts ON ts.sequence_id = ti.sequence_id
            JOIN room_ref AS r ON r.room_nid = ts.room_nid WHERE r.room_id = ?1 AND ts.role = 1 AND ti.kind = 2 ORDER BY ti.order_key DESC
            """
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A thread's events in thread order.
private enum GuestThreadOrderProbe: StoreQuery {
    /// By the root's event ID.
    case events

    /// The root's event ID.
    typealias Bindings = String
    /// An event ID.
    typealias Row = String

    /// The SQL: `thread_item.kind` 1 is an event.
    var sql: StaticString {
        """
        SELECT er.event_id FROM thread_item AS ti JOIN event_ref AS er ON er.event_nid = ti.event_nid
        JOIN event_ref AS root ON root.event_nid = ti.root_nid WHERE root.event_id = ?1 AND ti.kind = 1 ORDER BY ti.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
