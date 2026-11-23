import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The pagination controller against a scripted homeserver (DC 7.4): targets, budget, single flight, the
/// progress rule, failures and stale pages. The scripted server is a weaker oracle (written by Fabric's
/// authors); `PaginationContractTests` checks what they depend on in tuwunel's answers.
@Suite(.serialized, .scratchDirectory)
struct PaginationControllerTests {
    /// A visible gap is paged backward until enough rows were added: one page of 200 satisfies a target of 30,
    /// places events 191 to 390 right before the batch, and leaves the gap older than them with the page's `end`.
    @Test func visibleGapPagesUntilEnoughRowsThenStops() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "vg", head: 401))
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let gap = try #require(try await fixture.shape().gaps.first?.id)

        // Act
        let result = await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: try VisibleItemTarget(30)))
        let after = try await fixture.shape()

        // Assert
        guard case .paged(let report) = result else {
            Issue.record("unexpected result \(result)")
            return
        }
        #expect(report.requests == 1)
        #expect(report.placed == 200)
        #expect(report.visible == 200)
        #expect(report.stop == .targetReached)
        #expect(after.shape.main == [.gap(ShapeGap(backward: 191, forward: nil, cause: .limitedSync))] + (191...400).map(ShapeItem.event))
        #expect(await fixture.server.requests(.messages).map(\.target).first?.contains("to=") == false)
    }

    /// DC 7.4 "Progress required" and "Errors never mean start of room": empty pages whose `end` repeats the
    /// request's `from` count against the gap, the third makes it `unavailable`, and no boundary appears; after
    /// the user's retry the real page places the events, and only the real start of the room is a boundary.
    @Test func emptyPagesRepeatingTheirTokenMakeGapUnavailableAndNeverRoomStart() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "np", head: 31))
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let gap = try #require(try await fixture.shape().gaps.first?.id)
        let empty: JSONValue = ["start": "t21", "end": "t21", "chunk": []]
        for _ in 0..<3 {
            await fixture.server.script(.messages, .body(empty))
        }
        let target = try VisibleItemTarget(20)

        // Act
        var results: [PaginationResult] = []
        var fills: [GapFillRow?] = []
        for _ in 0..<3 {
            results.append(await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: target)))
            fills.append(try await fixture.fill(of: gap))
            await fixture.clock.advance(by: .seconds(3_600))
        }
        let refused = await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: target))
        let boundariesWhileFailing = try await fixture.shape().shape.main.filter { if case .boundary = $0 { true } else { false } }
        try await fixture.controller.resetUnavailable(gap)
        let retried = await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: target))
        let after = try await fixture.shape()

        // Assert
        #expect(fills.map { $0?.fill } == [.retrying, .retrying, .unavailable])
        #expect(fills.map { $0?.attempts } == [1, 2, 3])
        #expect(fills.first??.lastFailure == "noProgress")
        #expect(results.dropLast().allSatisfy { if case .paged(let report) = $0 { report.stop == .noProgress } else { false } })
        #expect(refused == .unavailable(gap))
        #expect(boundariesWhileFailing.isEmpty)
        guard case .paged(let report) = retried else {
            Issue.record("unexpected result \(retried)")
            return
        }
        #expect(report.stop == .boundary(.roomStart))
        #expect(after.shape.main == [.boundary(.roomStart)] + (0...30).map(ShapeItem.event))
    }

    /// A definitive rejection makes the gap `unavailable` and a transient failure makes it `failing` with a
    /// retry instant; neither places a boundary or any event.
    @Test func failedRequestsMarkTheGapButNeverTheRoomStart() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "fr", head: 31))
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let gap = try #require(try await fixture.shape().gaps.first?.id)
        await fixture.server.script(.messages, .failure(.serverUnavailable(status: 503)))
        await fixture.server.script(.messages, .failure(.rejected(.forbidden, status: 403)))
        let target = try VisibleItemTarget(5)

        // Act
        let transient = await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: target))
        let waiting = await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: target))
        let afterTransient = try await fixture.fill(of: gap)
        await fixture.clock.advance(by: .seconds(120))
        let definitive = await fixture.controller.paginate(.visibleGap(gap, targetVisibleItems: target))
        let afterDefinitive = try await fixture.fill(of: gap)
        let shape = try await fixture.shape()

        // Assert
        #expect(transient == .failing(gap, .serverTransient))
        #expect(waiting == .failing(gap, .serverTransient))
        #expect(await fixture.server.requests(.messages).count == 2)
        #expect(afterTransient == GapFillRowValue(fill: .retrying, attempts: 1, lastFailure: "serverTransient").row)
        #expect(definitive == .unavailable(gap))
        #expect(afterDefinitive?.fill == .unavailable)
        #expect(shape.shape.main == [.gap(ShapeGap(backward: 21, forward: nil, cause: .limitedSync))] + (21...30).map(ShapeItem.event))
    }

    /// One request per room and direction: a second demand for a gap whose page request the server holds joins that
    /// request instead of sending its own, and both see its result; every event is placed once. The test acts only
    /// once the server holds the first request and once the controller counts the second demand as waiting for it.
    @Test func twoDemandsJoinOneHeldPageRequest() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "sf", head: 301))
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let gap = try #require(try await fixture.shape().gaps.first?.id)
        await fixture.server.hold(.messages)
        let target = try VisibleItemTarget(10)
        let controller = fixture.controller
        let first = Task { await controller.paginate(.visibleGap(gap, targetVisibleItems: target)) }
        await fixture.server.awaitHeld(.messages, count: 1)
        let second = Task { await controller.paginate(.visibleGap(gap, targetVisibleItems: target)) }
        await controller.awaitWaitingDemands(of: fixture.room.room, .backward, count: 1)
        let requestsWhileHeld = await fixture.server.requests(.messages).count

        // Act
        await fixture.server.release(.messages)
        let results = [await first.value, await second.value]
        let requests = await fixture.server.requests(.messages).count
        let waitingAfter = await controller.waitingDemands(of: fixture.room.room, .backward)
        let shape = try await fixture.shape()

        // Assert
        #expect(requestsWhileHeld == 1)
        #expect(results[0] == results[1])
        #expect(requests == 1)
        #expect(waitingAfter == 0)
        #expect(shape.shape.main == [.gap(ShapeGap(backward: 91, forward: nil, cause: .limitedSync))] + (91...300).map(ShapeItem.event))
    }

    /// A reader's demand for one gap of a room never takes the answer of a request for another gap of it (the owner's
    /// report of 2026-11-22: "Load missing messages" spun and loaded nothing until the third press). The background
    /// history fetch pages the room's newest gap (71 back to 61) while the reader asks for the older gap at the top
    /// (51 back): the reader's demand waits for the room's request in flight, then sends its own, and its gap is filled.
    @Test func aDemandForAnotherGapWaitsThenFillsItsOwn() async throws {
        // Arrange
        var room = try ServerRoom(tag: "og", head: 61)
        let fixture = try await PaginationFixture.make(room)
        try await fixture.createRoom()
        try await fixture.applySync(try room.sync(since: nil, limit: 10, epoch: 1))
        room.head = 81
        await fixture.server.setHead(81)
        try await fixture.applySync(try room.sync(since: 61, limit: 10, epoch: 1))
        let gaps = try await fixture.shape().gaps.map(\.id)
        let older = try #require(gaps.first)
        await fixture.server.hold(.messages)
        let controller = fixture.controller
        let background = Task { await controller.paginate(.historyFetch(room.room)) }
        await fixture.server.awaitHeld(.messages, count: 1)
        let target = try VisibleItemTarget(10)
        let reader = Task { await controller.paginate(.visibleGap(older, targetVisibleItems: target)) }
        await controller.awaitWaitingDemands(of: room.room, .backward, count: 1)

        // Act
        await fixture.server.release(.messages)
        _ = await background.value
        let result = await reader.value
        let shape = try await fixture.shape()

        // Assert
        #expect(gaps.count == 2)
        guard case .paged(let report) = result else {
            Issue.record("the reader's demand ended \(result)")
            return
        }
        #expect(report.placed > 0)
        #expect(shape.shape.main.contains(.event(50)))
        #expect(shape.shape.main.contains(.event(41)))
        #expect(await fixture.server.requests(.messages).count == 2)
    }

}

/// A gap fill row built from its values, for comparisons.
struct GapFillRowValue {
    /// `fill`.
    let fill: GapFill
    /// `attempts`.
    let attempts: Int64
    /// `last_failure`.
    let lastFailure: String?

    /// The values as the probe returns them.
    var row: GapFillRow? {
        GapFillRow(fill: fill, attempts: attempts, lastFailure: lastFailure)
    }
}
