import AppKit
import FabricComponents
import FabricAPI
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Opening a conversation at a linked message far behind what is stored (a permalink, ES 1.8.5; DC 7.5), through the
/// production timeline view over a `ServerModel` that serves `/context` and `/messages`: the message is fetched with
/// its context into an island, the transcript says it is loading meanwhile, lands on the message, and keeps it on screen
/// while the history around it fills; a fetch that fails says why and Try Again fetches it.
@Suite(.serialized, .scratchDirectory)
@MainActor
struct TimelineJumpUITests {
    /// `GET /rooms/{roomId}/context/{eventId}` of any room.
    static let context = RequestPattern(.get, pathPrefix: "/_matrix/client/v3/rooms/")

    /// The I2 shape: a room of 300 messages of which the store holds the 20 newest, opened at its first message. While
    /// its context is on its way the transcript says "Loading the linked message…", once the fetch has run the grace a
    /// cold read gives (`jumpLoadingGrace`; a message that lands sooner shows no line); then the message is on screen, and
    /// it stays where it landed while the history after it fills below (a window around an old message is not followed
    /// to its last row, even when it is shorter than the screen); within a point, since the measured height of a row above
    /// the message may settle by a fraction after it lands.
    @Test func linkToTheFirstOfALongHistoryLandsOnItAndKeepsItOnScreen() async throws {
        // Arrange
        let world = try await GapWorld.make(timelineLimit: 20)
        try await world.bobSends(300, prefix: "long")
        try await world.sync()
        let first = try #require(world.serverMessages.first)
        world.server.hold(Self.context) { $0.path.contains("/context/") }
        let reader = GapReader(world: world, holding: false, anchor: .around(try EventId(first)))
        defer { reader.close() }

        // Act
        await reader.harness.run { reader.harness.timeline.jumpStatus.status == .loading }
        let hiddenWithinGrace = reader.harness.timeline.jumpStatus.isHidden
        await reader.harness.time.advance(by: TimelineViewController.jumpLoadingGrace)
        await reader.harness.run { !reader.harness.timeline.jumpStatus.isHidden }
        let whileFetching = reader.harness.timeline.jumpStatus.status
        let visibleWhileFetching = !reader.harness.timeline.jumpStatus.isHidden
        world.server.release(Self.context)
        await reader.harness.run { reader.harness.offset(ofEvent: first) != nil }
        await reader.showStored()
        let landed = reader.harness.offset(ofEvent: first)
        let rested = await reader.rest()
        let after = reader.harness.offset(ofEvent: first)
        let height = reader.harness.clip?.bounds.height ?? 0
        let shown = reader.harness.shownEvents
        let window = "rested \(rested), \(shown.count) rows shown, first shown \(shown.first == first), \(String(describing: shown.first)) to \(String(describing: shown.last))"

        // Assert
        #expect(hiddenWithinGrace)
        #expect(whileFetching == .loading)
        #expect(visibleWhileFetching)
        #expect(landed.map { $0 >= 0 && $0 < height } == true)
        #expect(rested, "\(window)")
        #expect(
            after.flatMap { after in landed.map { abs(after - $0) <= 1 } } == true,
            "landed at \(String(describing: landed)), then at \(String(describing: after)); \(window)")
        #expect(reader.harness.timeline.jumpStatus.status == .hidden)
    }

    /// The order a loaded Mac gave the I2 shape (2026-11-22): the window reads the history above the linked message and
    /// the pages after it, and the request for those pages ends while the list still measures their rows, before the
    /// frame that draws them; then the background history fetch joins the message's history to the room's. The message
    /// stays where it landed and on screen: the list asks the window to move only from rows it has drawn. Asked from the
    /// shorter rows drawn before, it moved the window onto the first row of the message's history, a place the join
    /// removes, and the transcript went blank.
    @Test func linkedMessageStaysWhenAPageEndsBeforeTheWindowsReadIsDrawn() async throws {
        // Arrange
        let world = try await GapWorld.make(timelineLimit: 20)
        try await world.bobSends(300, prefix: "long")
        try await world.sync()
        let first = try #require(world.serverMessages.first)
        let linked = try EventId(first)
        let reader = GapReader(world: world, holding: true, anchor: .around(linked))
        defer { reader.close() }
        let harness = reader.harness
        await harness.run { harness.offset(ofEvent: first) != nil }
        await reader.showStored()
        let landed = harness.offset(ofEvent: first)
        await harness.run { reader.reports.held > 0 }
        await harness.run {
            guard case .loaded(let loaded) = harness.model.content, case .boundary = loaded.output.older else {
                return false
            }
            return harness.model.queryTasks <= 1 && !harness.timeline.isPreparingRows && harness.scheduler.state == .paused
        }
        let readsBefore = harness.model.windowReads
        let shownBefore = harness.timeline.displayed.count
        reader.reports.releaseAll()
        await reader.reports.untilHeld()
        await harness.run { harness.model.windowReads > readsBefore }
        let drawnBehindTheRead = harness.timeline.displayed.count == shownBefore && harness.model.rows.count > shownBefore

        // Act
        await withCheckedContinuation { (ended: CheckedContinuation<Void, Never>) in
            harness.timeline.onHistoryRequestEnded = {
                harness.timeline.onHistoryRequestEnded = {}
                ended.resume()
            }
            reader.reports.releaseAll()
        }
        await reader.rest()
        for _ in 0..<4 {
            guard case .paged = await world.controller.paginate(.historyFetch(world.room)) else {
                break
            }
        }
        await reader.rest()
        let after = harness.offset(ofEvent: first)

        // Assert
        #expect(drawnBehindTheRead)
        #expect(landed.map { $0 >= 0 } == true)
        #expect(after.flatMap { after in landed.map { abs(after - $0) <= 1 } } == true, "landed at \(String(describing: landed)), then at \(String(describing: after))")
        #expect(harness.model.anchor == .around(linked))
    }

    /// The context of the linked message fails (a server error): the transcript says the message couldn't be loaded and
    /// offers Try Again; once the retry wait is over, Try Again fetches it and the transcript lands on it.
    @Test func failedLinkSaysSoAndTryAgainLandsOnTheMessage() async throws {
        // Arrange
        let world = try await GapWorld.make(timelineLimit: 20)
        try await world.bobSends(100, prefix: "long")
        try await world.sync()
        let first = try #require(world.serverMessages.first)
        world.server.enqueue(.response(.matrixError(status: 500, errcode: "M_UNKNOWN", message: "failing for the test")), for: Self.context)
        let reader = GapReader(world: world, holding: false, anchor: .around(try EventId(first)))
        defer { reader.close() }

        // Act
        await reader.harness.run { reader.harness.timeline.jumpStatus.status == .failed }
        let failed = reader.harness.timeline.jumpStatus.status
        let offersRetry = !reader.harness.timeline.jumpStatus.retry.isHidden
        await world.time.advance(by: .seconds(600))
        reader.harness.timeline.jumpStatus.retry.performClick(nil)
        await reader.harness.run { reader.harness.offset(ofEvent: first) != nil }

        // Assert
        #expect(failed == .failed)
        #expect(offersRetry)
        #expect(reader.harness.offset(ofEvent: first) != nil)
        #expect(reader.harness.timeline.jumpStatus.status == .hidden)
    }

    /// The linked message's context never comes back (the server holds the request): once the bound passes on the
    /// timeline's clock the transcript stops saying it is loading and says the message couldn't be loaded, with Try Again;
    /// the answer that comes after all still lands the transcript on the message. The bound counts from the request for
    /// the message, which the model makes when it applies the window's first read ("loading" shows from the start), so the
    /// clock moves only once that read is applied.
    @Test func linkThatTakesTooLongSaysSoAfterTheBoundAndStillLandsWhenTheAnswerComes() async throws {
        // Arrange
        let world = try await GapWorld.make(timelineLimit: 20)
        try await world.bobSends(100, prefix: "long")
        try await world.sync()
        let first = try #require(world.serverMessages.first)
        world.server.hold(Self.context) { $0.path.contains("/context/") }
        let reader = GapReader(world: world, holding: false, anchor: .around(try EventId(first)))
        defer { reader.close() }
        await reader.harness.run { reader.harness.timeline.jumpStatus.status == .loading }
        await reader.harness.run { if case .loaded = reader.harness.model.content { true } else { false } }

        // Act
        reader.harness.echoes.advance(by: TimelineModel.focusBound - .seconds(1))
        await reader.harness.run { reader.harness.scheduler.state == .paused }
        let beforeTheBound = reader.harness.timeline.jumpStatus.status
        reader.harness.echoes.advance(by: .seconds(1))
        await reader.harness.run { reader.harness.timeline.jumpStatus.status == .failed }
        let afterTheBound = reader.harness.timeline.jumpStatus.status
        let offersRetry = !reader.harness.timeline.jumpStatus.retry.isHidden
        world.server.release(Self.context)
        await reader.harness.run { reader.harness.offset(ofEvent: first) != nil }

        // Assert
        #expect(beforeTheBound == .loading)
        #expect(afterTheBound == .failed)
        #expect(offersRetry)
        #expect(reader.harness.offset(ofEvent: first) != nil)
        #expect(reader.harness.timeline.jumpStatus.status == .hidden)
    }

    /// A link to a message the room does not have: the transcript says it couldn't be found, with nothing to try again.
    @Test func linkToAMessageTheRoomDoesNotHaveSaysItCouldNotBeFound() async throws {
        // Arrange
        let world = try await GapWorld.make(timelineLimit: 20)
        try await world.bobSends(30, prefix: "long")
        try await world.sync()
        let reader = GapReader(world: world, holding: false, anchor: .around(try EventId("$not-in-this-room")))
        defer { reader.close() }

        // Act
        await reader.harness.run { reader.harness.timeline.jumpStatus.status == .notFound }

        // Assert
        #expect(reader.harness.timeline.jumpStatus.status == .notFound)
        #expect(reader.harness.timeline.jumpStatus.retry.isHidden)
        #expect(!reader.harness.timeline.jumpStatus.isHidden)
    }
}
