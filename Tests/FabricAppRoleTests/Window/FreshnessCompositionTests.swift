import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSQLite
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestStore
import FabricTestTime
import FabricUI
import Foundation
import Synchronization
import Testing

/// The account freshness board fed through the production composition (ES 1.3.7, 1.8.3, DC 6.3, STARTUP-06, DESIGN
/// 3.4.9 and 3.20.2; CR-W13-164, CR-W13-169): the app's `AppProcess` hands its board to the runtime, each owner's
/// `AccountFreshness` reports the sync engine's freshness with the path, the engine's server trouble and the
/// coordinator's reach of the homeserver folded in, the composition seeds each opened account from its store, and the
/// window's room list reads the same board. Each step is driven on the scene's clock and its in-process homeserver, and
/// each wait ends at an event or fails at rest; a wait for rest alone (`rest()`) must end `.resting`, so a rest the rest
/// rule refuses (`exchangesUnmatched`, CR-W13-168) fails the test there.
@MainActor
@Suite(.scratchDirectory)
struct FreshnessCompositionTests {
    /// One account through every transition: `neverLoaded` while its first sync is pending, `live` once it is applied,
    /// offline for no path when the Mac loses it, still so when the path returns until the coordinator hears the
    /// reconnect's answer (2 s later, the coordinator's network epoch), `live` again, server trouble beside `live` once three syncs in a
    /// row are answered 503 (an answer is never offline, ES 1.3.7), and `live` once a sync is applied again; the room
    /// list's model shows the board's standing and freshness, and the window's footer draws no line of the list's for
    /// no path (`noPath`), neither while the path is gone nor while its return waits for an answer, leaving it to the
    /// path's own line after its 3 s grace (C36, 3.20.2).
    @Test func accountGoesFromLoadingToLiveNoPathReconnectingAndServerTroubleAndBack() async throws {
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
        let atFirstFrame = board.standing(of: key)

        // Act
        await scene.settle { scene.syncParked(from: nil) }
        let firstSyncPending = board.standing(of: key)
        #expect(scene.answerSync(from: nil, with: try AppScene.syncResponse(next: "s1", room: Self.room, messages: ["hello"], joining: true)))
        await scene.settle { scene.syncParked(from: "s1") && model.freshness == .live && Self.footerStatus(of: composition) == nil }
        let applied = board.standing(of: key)
        let liveStatus = Self.footerStatus(of: composition)
        events.goOffline()
        let health = try #require(composition.window?.session?.health)
        await scene.settle { model.freshness == .offline && health.isOffline && Self.footerStatus(of: composition) == nil }
        let pathLost = board.standing(of: key)
        let pathLostStatus = Self.footerStatus(of: composition)
        events.goOnline()
        let restWithThePathBack = await scene.rest()
        let pathRegained = board.standing(of: key)
        let pathRegainedList = StandingReading(standing: model.standing, status: Self.footerStatus(of: composition))
        await scene.time.advance(by: Self.epochDebounce)
        await scene.settle { model.freshness == .live && scene.syncRequests(from: "s1") == 3 && scene.syncParked(from: "s1") }
        let reconnected = board.standing(of: key)
        let afterFirstRefusal = await Self.refuseSync(on: scene, board: board, account: key, thenAdvance: .seconds(2))
        let afterSecondRefusal = await Self.refuseSync(on: scene, board: board, account: key, thenAdvance: .seconds(4))
        #expect(scene.answerSync(from: "s1", with: Self.unavailable))
        await scene.settle { board.standing(of: key) == .serverTrouble(.live) }
        let troubled = board.standing(of: key)
        let troubledList = ListReading(freshness: model.freshness, status: Self.footerStatus(of: composition))
        await scene.time.advance(by: .seconds(8))
        await scene.settle { scene.syncParked(from: "s1") }
        #expect(scene.answerSync(from: "s1", with: try AppScene.syncResponse(next: "s2", room: Self.room, messages: ["back"], joining: false)))
        await scene.settle { scene.syncParked(from: "s2") && board.standing(of: key) == .answering(.live) }
        let answeredAgain = board.standing(of: key)
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(atFirstFrame == .answering(.neverLoaded))
        #expect(firstSyncPending == .answering(.neverLoaded))
        #expect(applied == .answering(.live))
        #expect(liveStatus == nil)
        #expect(pathLost == .noPath)
        #expect(pathLostStatus == nil)
        #expect(restWithThePathBack == .resting)
        #expect(pathRegained == .noPath)
        #expect(pathRegainedList == StandingReading(standing: .noPath, status: nil))
        #expect(reconnected == .answering(.live))
        #expect(afterFirstRefusal == .answering(.live))
        #expect(afterSecondRefusal == .answering(.live))
        #expect(troubled == .serverTrouble(.live))
        #expect(troubledList == ListReading(freshness: .live, status: nil))
        #expect(answeredAgain == .answering(.live))
        #expect(end == .quit)
    }

    /// A homeserver lost at the connection while the network path stays up (a reset after every request, each taking a
    /// second, so the engine retries at once) is offline from the second failure in a row, the coordinator's
    /// `serverUnreachable` (ES 1.3.7), and the window's footer says so as the server out of reach, "Can't reach
    /// fabric.test · Fabric will keep trying" (ES 1.8.3, DESIGN.md 3.20.2, MAP §21), never the no-path line "Offline ·
    /// Fabric will reconnect"; its next answer makes the stream `live` again. Before CR-W13-169 the board stayed `live`
    /// for the whole outage.
    @Test func connectionFailuresWithThePathUpShowTheServerUnreachableUntilItAnswersAgain() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        scene.server.setLongPolls(.parkUntilAnswered)
        let account = try await scene.signIn()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let board = try #require(composition.process?.freshness)
        let list = try #require(composition.window?.session?.list)
        let model = try #require(list.model)
        let key = account.key
        await scene.settle { scene.syncParked(from: nil) }
        #expect(scene.answerSync(from: nil, with: try AppScene.syncResponse(next: "s1", room: Self.room, messages: ["hello"], joining: true)))
        await scene.settle { scene.syncParked(from: "s1") && model.freshness == .live }

        // Act
        await scene.time.advance(by: Self.slowFailure)
        #expect(scene.failSync(from: "s1", with: .connectionLost))
        await scene.settle { scene.syncRequests(from: "s1") == 2 && scene.syncParked(from: "s1") }
        let afterFirstFailure = board.standing(of: key)
        await scene.time.advance(by: Self.slowFailure)
        #expect(scene.failSync(from: "s1", with: .connectionLost))
        await scene.settle {
            board.standing(of: key) == .serverUnreachable && Self.footerStatus(of: composition) != nil && scene.syncParked(from: "s1")
        }
        let unreachable = board.standing(of: key)
        let unreachableList = ListReading(freshness: model.freshness, status: Self.footerStatus(of: composition))
        #expect(scene.answerSync(from: "s1", with: try AppScene.syncResponse(next: "s2", room: Self.room, messages: ["back"], joining: false)))
        await scene.settle { scene.syncParked(from: "s2") && board.standing(of: key) == .answering(.live) && model.freshness == .live }
        let answered = board.standing(of: key)
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(afterFirstFailure == .answering(.live))
        #expect(unreachable == .serverUnreachable)
        #expect(unreachableList == ListReading(freshness: .offline, status: Self.unreachableLine(of: account.userId)))
        #expect(answered == .answering(.live))
        #expect(end == .quit)
    }

    /// After the Mac's path goes and comes back, the reconnect's own request (2 s later, the coordinator's network
    /// epoch) is answered 503, and so are the two after it: the first answer ends the offline, since any HTTP answer
    /// proves the homeserver reachable (ES 1.3.7), so the board reads answering and `live`, and the third is server
    /// trouble beside `live`, never offline; the room list stays live, and a sync applied afterwards ends the trouble.
    /// Before CR-W13-169's repair the returned path waited for news from the engine, which error answers never bring, so
    /// the account read "Offline · Fabric will reconnect" for the whole outage.
    @Test func errorAnswersAfterTheNetworkReturnsAreServerTroubleNeverOffline() async throws {
        // Arrange
        let events = ScriptedSystemEvents()
        let scene = try AppScene(wire: .homeserver, systemEvents: events)
        scene.server.setLongPolls(.parkUntilAnswered)
        let account = try await scene.signIn()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let board = try #require(composition.process?.freshness)
        let list = try #require(composition.window?.session?.list)
        let model = try #require(list.model)
        let key = account.key
        await scene.settle { scene.syncParked(from: nil) }
        #expect(scene.answerSync(from: nil, with: try AppScene.syncResponse(next: "s1", room: Self.room, messages: ["hello"], joining: true)))
        await scene.settle { scene.syncParked(from: "s1") && model.freshness == .live }
        events.goOffline()
        await scene.settle { board.standing(of: key) == .noPath }
        events.goOnline()
        await scene.time.advance(by: Self.epochDebounce)
        await scene.settle { scene.syncRequests(from: "s1") == 2 && scene.syncParked(from: "s1") }
        let reconnecting = board.standing(of: key)

        // Act
        let afterFirstRefusal = await Self.refuseSync(on: scene, board: board, account: key, thenAdvance: .seconds(2))
        let afterSecondRefusal = await Self.refuseSync(on: scene, board: board, account: key, thenAdvance: .seconds(4))
        let afterThirdRefusal = await Self.refuseSync(on: scene, board: board, account: key, thenAdvance: .seconds(8))
        let troubledList = ListReading(freshness: model.freshness, status: Self.footerStatus(of: composition))
        #expect(scene.answerSync(from: "s1", with: try AppScene.syncResponse(next: "s2", room: Self.room, messages: ["back"], joining: false)))
        await scene.settle { scene.syncParked(from: "s2") && board.standing(of: key) == .answering(.live) }
        let answered = board.standing(of: key)
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(reconnecting == .noPath)
        #expect(afterFirstRefusal == .answering(.live))
        #expect(afterSecondRefusal == .answering(.live))
        #expect(afterThirdRefusal == .serverTrouble(.live))
        #expect(troubledList == ListReading(freshness: .live, status: nil))
        #expect(answered == .answering(.live))
        #expect(end == .quit)
    }

    /// A homeserver that refuses connections at once (three resets in a row, each returning at once, so the engine
    /// backs off from them: its own `offline`, and the coordinator's `serverUnreachable` from the second) and then
    /// answers 503 while it boots: the first 503 ends the offline, since any HTTP answer proves the homeserver
    /// reachable (ES 1.3.7), and the third is server trouble beside `live`, never offline; a sync applied afterwards ends
    /// the trouble. While the engine backs off, the window's footer says "Can't reach fabric.test · Fabric will keep
    /// trying" (DESIGN.md 3.20.2), never the no-path offline line. Before CR-W13-169's repair the engine's own `offline`
    /// lasted until it applied a response, so the account read "Can't reach example.org" for as long as the server
    /// answered with errors.
    @Test func errorAnswersAfterFastConnectionFailuresAreServerTroubleNeverOffline() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        scene.server.setLongPolls(.parkUntilAnswered)
        let account = try await scene.signIn()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let board = try #require(composition.process?.freshness)
        let list = try #require(composition.window?.session?.list)
        let model = try #require(list.model)
        let key = account.key
        await scene.settle { scene.syncParked(from: nil) }
        #expect(scene.answerSync(from: nil, with: try AppScene.syncResponse(next: "s1", room: Self.room, messages: ["hello"], joining: true)))
        await scene.settle { scene.syncParked(from: "s1") && model.freshness == .live }
        for retry in 2...3 {
            #expect(scene.failSync(from: "s1", with: .connectionLost))
            await scene.settle { scene.syncRequests(from: "s1") == retry && scene.syncParked(from: "s1") }
        }
        #expect(scene.failSync(from: "s1", with: .connectionLost))
        let restBackingOff = await scene.rest()
        let backingOff = board.standing(of: key)
        let backingOffList = ListReading(freshness: model.freshness, status: Self.footerStatus(of: composition))
        await scene.time.advance(by: Self.spinBackoff)
        await scene.settle { scene.syncRequests(from: "s1") == 4 && scene.syncParked(from: "s1") }

        // Act
        let afterFirstRefusal = await Self.refuseSync(on: scene, board: board, account: key, thenAdvance: .seconds(2))
        let afterSecondRefusal = await Self.refuseSync(on: scene, board: board, account: key, thenAdvance: .seconds(4))
        let afterThirdRefusal = await Self.refuseSync(on: scene, board: board, account: key, thenAdvance: .seconds(8))
        let troubledList = ListReading(freshness: model.freshness, status: Self.footerStatus(of: composition))
        #expect(scene.answerSync(from: "s1", with: try AppScene.syncResponse(next: "s2", room: Self.room, messages: ["back"], joining: false)))
        await scene.settle { scene.syncParked(from: "s2") && board.standing(of: key) == .answering(.live) }
        let answered = board.standing(of: key)
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(restBackingOff == .resting)
        #expect(backingOff == .serverUnreachable)
        #expect(backingOffList == ListReading(freshness: .offline, status: Self.unreachableLine(of: account.userId)))
        #expect(afterFirstRefusal == .answering(.live))
        #expect(afterSecondRefusal == .answering(.live))
        #expect(afterThirdRefusal == .serverTrouble(.live))
        #expect(troubledList == ListReading(freshness: .live, status: nil))
        #expect(answered == .answering(.live))
        #expect(end == .quit)
    }

    /// A full disk after server trouble, once the server answers again (the test VFS's `fullUntilReleased` over the
    /// account's store folder, armed before the answer): the answer is read, so the trouble ends, and the storage fault
    /// that stops its units from committing is the store's, shown by the storage banner, never the server's: the board
    /// stays answering and `live` while the disk is full, and the sync applies once space comes back. Before CR-W13-169
    /// the engine said `healthy` only at a committed unit and attached the server's health to the storage backoff, so the
    /// account read offline for as long as the disk stayed full.
    @Test func fullDiskAfterServerTroubleLeavesTheStreamAnsweringUntilItCommits() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        let account = try await scene.signIn()
        let world = try TestStorage.world(at: StoreLocation(root: scene.paths, account: account.key).paths.directory)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let board = try #require(composition.process?.freshness)
        let key = account.key
        await scene.settle { scene.syncParked(from: nil) }
        #expect(scene.answerSync(from: nil, with: try AppScene.syncResponse(next: "s1", room: Self.room, messages: ["hello"], joining: true)))
        await scene.settle { scene.syncParked(from: "s1") && board.standing(of: key) == .answering(.live) }
        _ = await Self.refuseSync(on: scene, board: board, account: key, thenAdvance: .seconds(2))
        _ = await Self.refuseSync(on: scene, board: board, account: key, thenAdvance: .seconds(4))
        let troubled = await Self.refuseSync(on: scene, board: board, account: key, thenAdvance: .seconds(8))

        // Act
        let problems = try #require(composition.process?.environment.board)
        world.arm([SQLiteFaultRule(at: try #require(SQLiteIOOrdinal((world.ledger.lastOrdinal?.value ?? 0) + 1)), .fullUntilReleased)])
        #expect(scene.answerSync(from: "s1", with: try AppScene.syncResponse(next: "s2", room: Self.room, messages: ["during"], joining: false)))
        await scene.settle(untilAsync: { await problems.accountProblem(of: key) == .storageUnavailable(.full) })
        let whileFull = board.standing(of: key)
        world.releaseFull()
        await scene.time.advance(by: .seconds(2))
        await scene.settle { scene.syncParked(from: "s1") }
        let beforeRetry = board.standing(of: key)
        #expect(scene.answerSync(from: "s1", with: try AppScene.syncResponse(next: "s2", room: Self.room, messages: ["during"], joining: false)))
        await scene.settle(untilAsync: {
            let problem = await problems.accountProblem(of: key)
            return problem == nil && scene.syncParked(from: "s2")
        })
        let committed = board.standing(of: key)
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(troubled == .serverTrouble(.live))
        #expect(whileFull == .answering(.live))
        #expect(beforeRetry == .answering(.live))
        #expect(committed == .answering(.live))
        #expect(end == .quit)
    }

    /// A relaunch over a loaded store reads `catchingUp` from the store at the first frame, before any request, still
    /// `catchingUp` while the new owner's first sync is parked at the server, and `live` once its answer is applied.
    /// The server's count of `/sync` requests from `s1` is taken inside the first frame's milestone, as the launch path's
    /// tests take theirs, and read only once the relaunch's own `/sync` is parked: the runtime starts right after the
    /// first frame, so a count read when the wait for the milestone returns may already hold that request.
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
        let server = scene.server
        let requestsAtFirstFrame = Mutex<Int?>(nil)
        milestones.observe { milestone in
            guard milestone.kind == "firstFrame" else {
                return
            }
            let count = server.exchanges(matching: .sync).count { $0.request.queryValue("since") == "s1" }
            requestsAtFirstFrame.withLock { $0 = $0 ?? count }
        }
        let key = account.key
        let requestsBefore = scene.syncRequests(from: "s1")

        // Act
        let second = scene.composition(recording: milestones)
        let run = scene.launch(second)
        await scene.settle { milestones.index(of: "firstFrame") != nil }
        let board = try #require(second.process?.freshness)
        let atFirstFrame = board.freshness(of: key)
        await scene.settle { scene.syncRequests(from: "s1") == requestsBefore + 1 && scene.syncParked(from: "s1") }
        let whileFirstSyncParked = board.freshness(of: key)
        #expect(scene.answerSync(from: "s1", with: try AppScene.syncResponse(next: "s2", room: Self.room, messages: ["later"], joining: false)))
        let model = try #require(second.window?.session?.list.model)
        await scene.settle { scene.syncParked(from: "s2") && model.freshness == .live }
        let applied = board.freshness(of: key)
        let end = await scene.quit(second, run: run)
        second.window?.close()

        // Assert
        #expect(Self.isCatchingUp(atFirstFrame))
        #expect(requestsAtFirstFrame.withLock { $0 } == requestsBefore)
        #expect(Self.isCatchingUp(whileFirstSyncParked))
        #expect(applied == .live)
        #expect(end == .quit)
    }

    /// The room the scene's syncs bring.
    static let room = "!fresh:fabric.test"

    /// The coordinator's debounce of a restored path before its network epoch (ES 1.3.7).
    static let epochDebounce = Duration.seconds(2)

    /// How long each connection-level failure takes: a second, so the engine retries at once instead of backing off
    /// from a connection that fails at once (DC 6.3 failure table).
    static let slowFailure = Duration.seconds(1)

    /// The engine's backoff after its third connection failure in a row that returned at once: the first attempt of
    /// `RetryProfile.userVisible`, with the scene's fixed jitter (DC 6.3 failure table).
    static let spinBackoff = Duration.seconds(2)

    /// The answer of a server whose gateway is down.
    static let unavailable = ServerResponse.matrixError(status: 503, errcode: "M_UNKNOWN", message: "Service unavailable")

    /// Answers the parked `/sync` with a 503, reads `account` on `board` once the engine backs off (a rest that must end
    /// `.resting`, else an issue at `sourceLocation`, the caller's line), then moves the clock past the engine's backoff
    /// and waits for its next request from `s1`; returns what the board read during the backoff.
    static func refuseSync(
        on scene: AppScene, board: FreshnessBoard, account: AccountKey, thenAdvance backoff: Duration,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> StreamStanding {
        let requests = scene.syncRequests(from: "s1")
        #expect(scene.answerSync(from: "s1", with: unavailable), sourceLocation: sourceLocation)
        let rested = await scene.rest()
        #expect(rested == .resting, sourceLocation: sourceLocation)
        let standing = board.standing(of: account)
        await scene.time.advance(by: backoff)
        await scene.settle { scene.syncRequests(from: "s1") == requests + 1 && scene.syncParked(from: "s1") }
        return standing
    }

    /// The sentence of the window footer's line [C36] that states the list's stream standing (DESIGN.md 3.20.2: the
    /// list pane has no status line of its own), if one shows: the server out of reach, the no-path offline line (which
    /// the list must not draw for the server out of reach) or the first sync's loading line.
    static func footerStatus(of composition: AppComposition) -> String? {
        composition.window?.windowHealth.footer.lines.first { line in
            line.text.hasPrefix("Can't reach ") || line == HealthLine.offline || line.text == L10n.roomListLoading()
        }?.text
    }

    /// The footer's sentence while `user`'s homeserver is out of reach with the network path up (ES 1.8.3's
    /// `serverUnreachable`, DESIGN.md 3.20.2, MAP §21).
    static func unreachableLine(of user: UserId) -> String {
        "Can't reach \(user.server.rawValue) · Fabric will keep trying"
    }

    /// Whether `freshness` is catching up, since whichever commit.
    static func isCatchingUp(_ freshness: StreamFreshness) -> Bool {
        guard case .catchingUp = freshness else {
            return false
        }
        return true
    }
}

/// What the window shows for the account's stream: the room list model's standing and the footer line that states it.
struct StandingReading: Equatable {
    /// The model's standing.
    let standing: StreamStanding
    /// The footer's line for it [C36]; none for no path, which the path's own line says.
    let status: String?
}

/// What the window shows for the account's stream: the room list model's freshness and the footer line that states it.
struct ListReading: Equatable {
    /// The model's freshness.
    let freshness: StreamFreshness
    /// The footer's freshness line [C36]; none while live.
    let status: String?
}
