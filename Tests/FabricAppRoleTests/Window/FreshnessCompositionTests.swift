import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The account freshness board fed through the production composition (ES 1.8.3, DC 6.3, STARTUP-06, DESIGN 3.4.9 and
/// 3.20.2; CR-W13-164): the app's `AppProcess` hands its board to the runtime, each owner's `AccountFreshness` reports
/// the sync engine's freshness with the path and the server's reach folded in, the composition seeds each opened
/// account from its store, and the window's room list reads the same board. Each step is driven on the scene's clock and
/// its in-process homeserver, and each wait ends at an event or fails at rest.
@MainActor
@Suite(.scratchDirectory)
struct FreshnessCompositionTests {
    /// One account through every transition: `neverLoaded` while its first sync is pending, `live` once it is applied,
    /// `offline` when the Mac loses its path, still `offline` when the path returns until the reconnect's answer is
    /// applied (2 s later, the coordinator's network epoch), `live` again, `offline` once three syncs in a row reach no
    /// answer (`serverUnreachable`) and `live` once a sync is applied again; the room list's model and status line show
    /// the board's value.
    @Test func accountGoesFromLoadingToLiveOfflineReconnectingAndUnreachableAndBack() async throws {
        // Arrange
        let events = ScriptedSystemEvents()
        let scene = try AppScene(wire: .homeserver, systemEvents: events)
        let account = try await scene.signIn()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let board = try #require(composition.process?.freshness)
        let list = try #require(composition.window?.session?.list)
        let model = try #require(list.model)
        let key = account.key
        let atFirstFrame = board.freshness(of: key)

        // Act
        await scene.settle { scene.syncParked(from: nil) }
        let firstSyncPending = board.freshness(of: key)
        #expect(scene.answerSync(from: nil, with: try AppScene.syncResponse(next: "s1", room: Self.room, messages: ["hello"], joining: true)))
        await scene.settle { scene.syncParked(from: "s1") && model.freshness == .live && list.statusText == nil }
        let applied = board.freshness(of: key)
        let liveStatus = list.statusText
        events.goOffline()
        await scene.settle { model.freshness == .offline && list.statusText == RoomListText.status(.offline) }
        let pathLost = board.freshness(of: key)
        events.goOnline()
        _ = await scene.rest()
        let pathRegained = board.freshness(of: key)
        await scene.time.advance(by: Self.epochDebounce)
        await scene.settle { model.freshness == .live && scene.syncRequests(from: "s1") == 3 && scene.syncParked(from: "s1") }
        let reconnected = board.freshness(of: key)
        let afterFirstFailure = await Self.failSync(on: scene, board: board, account: key, thenAdvance: .seconds(2))
        let afterSecondFailure = await Self.failSync(on: scene, board: board, account: key, thenAdvance: .seconds(4))
        #expect(scene.answerSync(from: "s1", with: Self.unavailable))
        await scene.settle { model.freshness == .offline }
        let unreachable = board.freshness(of: key)
        await scene.time.advance(by: .seconds(8))
        await scene.settle { scene.syncParked(from: "s1") }
        #expect(scene.answerSync(from: "s1", with: try AppScene.syncResponse(next: "s2", room: Self.room, messages: ["back"], joining: false)))
        await scene.settle { scene.syncParked(from: "s2") && model.freshness == .live }
        let answeredAgain = board.freshness(of: key)
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(atFirstFrame == .neverLoaded)
        #expect(firstSyncPending == .neverLoaded)
        #expect(applied == .live)
        #expect(liveStatus == nil)
        #expect(pathLost == .offline)
        #expect(pathRegained == .offline)
        #expect(reconnected == .live)
        #expect(afterFirstFailure == .live)
        #expect(afterSecondFailure == .live)
        #expect(unreachable == .offline)
        #expect(answeredAgain == .live)
        #expect(end == .quit)
    }

    /// A relaunch over a loaded store reads `catchingUp` from the store at the first frame, before any request, still
    /// `catchingUp` while the new owner's first sync is parked at the server, and `live` once its answer is applied.
    @Test func relaunchedAccountIsCatchingUpFromItsStoreUntilItsFirstAnswerIsApplied() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        let account = try await scene.signIn()
        let first = scene.composition()
        let firstRun = scene.launch(first)
        await scene.runUntilFirstFrame()
        await scene.settle { scene.syncParked(from: nil) }
        #expect(scene.answerSync(from: nil, with: try AppScene.syncResponse(next: "s1", room: Self.room, messages: ["hello"], joining: true)))
        await scene.settle { scene.syncParked(from: "s1") }
        _ = await scene.quit(first, run: firstRun)
        first.window?.close()
        scene.server.setLongPolls(.parkUntilAnswered)
        let milestones = RecordedMilestones()
        let key = account.key

        // Act
        let second = scene.composition(recording: milestones)
        let run = scene.launch(second)
        await scene.settle { milestones.index(of: "firstFrame") != nil }
        let board = try #require(second.process?.freshness)
        let atFirstFrame = board.freshness(of: key)
        let requestsAtFirstFrame = scene.syncRequests(from: "s1")
        await scene.settle { scene.syncParked(from: "s1") }
        let whileFirstSyncParked = board.freshness(of: key)
        #expect(scene.answerSync(from: "s1", with: try AppScene.syncResponse(next: "s2", room: Self.room, messages: ["later"], joining: false)))
        let model = try #require(second.window?.session?.list.model)
        await scene.settle { scene.syncParked(from: "s2") && model.freshness == .live }
        let applied = board.freshness(of: key)
        let end = await scene.quit(second, run: run)
        second.window?.close()

        // Assert
        #expect(Self.isCatchingUp(atFirstFrame))
        #expect(requestsAtFirstFrame == 1)
        #expect(Self.isCatchingUp(whileFirstSyncParked))
        #expect(applied == .live)
        #expect(end == .quit)
    }

    /// The room the scene's syncs bring.
    static let room = "!fresh:fabric.test"

    /// The coordinator's debounce of a restored path before its network epoch (ES 1.3.7).
    static let epochDebounce = Duration.seconds(2)

    /// The answer of a server whose gateway is down.
    static let unavailable = ServerResponse.matrixError(status: 503, errcode: "M_UNKNOWN", message: "Service unavailable")

    /// Answers the parked `/sync` with a 503, reads `account` on `board` once the engine backs off, then moves the clock
    /// past the engine's backoff and waits for its next request from `s1`; returns what the board read during the
    /// backoff.
    static func failSync(
        on scene: AppScene, board: FreshnessBoard, account: AccountKey, thenAdvance backoff: Duration
    ) async -> StreamFreshness {
        let requests = scene.syncRequests(from: "s1")
        #expect(scene.answerSync(from: "s1", with: unavailable))
        _ = await scene.rest()
        let freshness = board.freshness(of: account)
        await scene.time.advance(by: backoff)
        await scene.settle { scene.syncRequests(from: "s1") == requests + 1 && scene.syncParked(from: "s1") }
        return freshness
    }

    /// Whether `freshness` is catching up, since whichever commit.
    static func isCatchingUp(_ freshness: StreamFreshness) -> Bool {
        guard case .catchingUp = freshness else {
            return false
        }
        return true
    }
}
