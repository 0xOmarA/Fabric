import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricUI
import Foundation
import Synchronization
import Testing

/// The app role's launch path (ES 1.9, C83, C74): the first frame is drawn from the store before the runtime starts.
///
/// In process, over the production composition (`AppScene`) on its manual clock: the in-process homeserver logs every
/// request the request coordinator starts, so "no request before the first frame" is a count at the server, and the
/// store is read back for decryption results, so "no decryption" is a property of the data, not of a mock. Every wait
/// ends at an event or fails as soon as the scene is at rest.
@MainActor
@Suite(.scratchDirectory)
struct LaunchPathTests {
    /// C83, C74: launching on an account of 30 rooms whose selected room holds a Megolm message this device never got
    /// the key for draws the first frame (the 30 rooms in the list, the selected room's window in the timeline, the
    /// encrypted message as awaiting decryption) with zero requests at the wire and zero decryption results in the
    /// store; only after the first frame does the runtime start, and then requests do leave.
    @Test func firstFrameMakesZeroRequestsAndZeroDecryptCalls() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        let account = try await scene.signIn()
        let rooms = try (0..<30).map { SceneRoom(room: try RoomId("!launch\($0):fabric.test"), name: "Room \($0)") }
        try await scene.join(rooms, in: account.key)
        let selected = rooms[0].room
        let encrypted = try EventId("$encrypted:fabric.test")
        try await scene.sync(
            [.text("$clear:fabric.test", in: selected, body: "hello", at: 1_700_000_100_000), .encrypted(encrypted.rawValue, in: selected, at: 1_700_000_200_000)],
            in: account.key)
        try await scene.select(selected, of: account.key)
        let composition = scene.composition()
        let count = Mutex<Int?>(nil)
        scene.milestones.observe { [server = scene.server] milestone in
            guard milestone.kind == "firstFrame" else { return }
            let requests = server.exchanges.count
            count.withLock { $0 = $0 ?? requests }
        }

        // Act
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let requestsAtFirstFrame = count.withLock { $0 }
        let roomsAtFirstFrame = composition.window?.session?.list.displayed.count
        let encryptedRow = composition.window?.timeline.displayed.first { $0.id == .item(.event(encrypted)) }?.content
        let decryptedAtFirstFrame = try await scene.read(account.key) { snapshot throws(StoreFailure) in
            try snapshot.query(DecryptedEventCount.all, NoBindings()).first ?? -1
        }
        await scene.settle { scene.milestones.index(of: "runtimeStarted") != nil && !scene.server.exchanges.isEmpty }
        let order = (scene.milestones.index(of: "firstFrame"), scene.milestones.index(of: "runtimeStarted"))
        let requestsAfter = scene.server.exchanges.count
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(requestsAtFirstFrame == 0)
        #expect(roomsAtFirstFrame == 30)
        #expect(decryptedAtFirstFrame == 0)
        #expect(Self.isAwaitingDecryption(encryptedRow))
        #expect((order.0 ?? Int.max) < (order.1 ?? Int.min))
        #expect(requestsAfter >= 1)
        #expect(end == .quit)
    }

    /// A window no display shows (hidden, minimized, covered, on another Space) gets no display refresh. The launch waits
    /// `AppComposition.firstFrameDeadline` for one and then starts the runtime without it: before the deadline nothing
    /// starts and no request leaves, at the deadline the runtime starts and requests leave, and no refresh ever ran. The
    /// engine never depends on the window being visible.
    @Test func aWindowNoDisplayShowsStartsTheRuntimeAtTheDeadline() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        _ = try await scene.signIn()
        scene.frames.covered = true
        let composition = scene.composition()

        // Act
        let run = scene.launch(composition)
        _ = await scene.rest()
        let startedBeforeTheDeadline = scene.milestones.index(of: "runtimeStarted") != nil
        let requestsBeforeTheDeadline = scene.server.exchanges.count
        await scene.time.advance(by: AppComposition.firstFrameDeadline)
        await scene.settle { scene.milestones.index(of: "runtimeStarted") != nil && !scene.server.exchanges.isEmpty }
        let refreshes = scene.frames.sources.map(\.refreshes)
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(!startedBeforeTheDeadline)
        #expect(requestsBeforeTheDeadline == 0)
        #expect(scene.milestones.index(of: "runtimeStarted") != nil)
        #expect(refreshes.allSatisfy { $0 == 0 })
        #expect(end == .quit)
    }

    /// The launch's first-frame deadline is work of the composition, counted in the scene's activity: once the launch
    /// rests at its gate with no refresh, the deadline's sleep is parked on the scene's clock, `firstFrameDeadline`
    /// ahead, by a tracked task, so the rest waited for it and the advance that follows reaches it. A composition built
    /// outside the activity (as the app and every test build it) ran the deadline as a plain task, which the rest did
    /// not wait for: its sleep had no task label, and it could park only after an advance had already moved the clock.
    /// The deadline counts from the launch; the covered window's frame ticks may move the clock while it waits.
    @Test func theFirstFrameDeadlineSleepsAsATrackedTaskOfTheComposition() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        _ = try await scene.signIn()
        scene.frames.covered = true
        let composition = scene.composition()

        // Act
        let launched = scene.time.continuous.now.offset
        let run = scene.launch(composition)
        _ = await scene.rest()
        let now = scene.time.continuous.now.offset
        let sleepers = scene.time.continuous.sleepers
        let phase = composition.phase
        let deadlines = sleepers.filter { $0.deadline - launched == AppComposition.firstFrameDeadline }
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(deadlines.count == 1, "phase \(phase), sleeping: \(sleepers.map { "\($0.label ?? "unlabelled") in \($0.deadline - now)" })")
        #expect(deadlines.first?.label != nil, "\(deadlines)")
        #expect(end == .quit)
    }

    /// A quit while the launch still waits for its first frame ends the run at once, without a refresh and without
    /// waiting for the launch's deadline (the clock does not move): the runtime is never started and no request leaves.
    @Test func aQuitBeforeAnyRefreshEndsTheRunAtOnceWithoutStartingTheRuntime() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        _ = try await scene.signIn()
        scene.frames.covered = true
        let composition = scene.composition()
        let run = scene.launch(composition)
        _ = await scene.rest()
        let clockBefore = scene.time.continuous.now

        // Act
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(end == .quit)
        #expect(scene.time.continuous.now == clockBefore)
        #expect(scene.milestones.index(of: "runtimeStarted") == nil)
        #expect(scene.server.exchanges.isEmpty)
        #expect(scene.frames.sources.allSatisfy { $0.refreshes == 0 })
    }

    /// An unreadable message in the room shown at launch names no remedy at the first frame, since the account's security
    /// overview is read only after it (ES-B1); once the window follows it, the row's remedies are the account's: it has no
    /// key storage (an earlier run's sync stored the stream position key storage is read at), so Import Keys… is offered.
    /// A window that never starts following leaves them unknown.
    @Test func anUnreadableRowShownAtTheFirstFrameGetsItsRemediesAfterIt() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        let account = try await scene.signIn()
        let room = try RoomId("!remedy:fabric.test")
        try await scene.join([SceneRoom(room: room, name: "Remedy")], in: account.key)
        let encrypted = try EventId("$unreadable:fabric.test")
        try await scene.sync([.encrypted(encrypted.rawValue, in: room, at: 1_700_000_200_000)], in: account.key)
        try await scene.select(room, of: account.key)
        try await scene.syncGlobalAccountData(type: "m.direct", content: "{}", in: account.key)
        let composition = scene.composition()

        // Act
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let atFirstFrame = composition.window?.timeline.undecryptableRemedies
        let rowAtFirstFrame = composition.window?.timeline.displayed.contains { $0.id == .item(.event(encrypted)) }
        await scene.settle { composition.window?.timeline.undecryptableRemedies != .unknown }
        let followed = composition.window?.timeline.undecryptableRemedies
        let end = await scene.quit(composition, run: run)

        // Assert
        #expect(rowAtFirstFrame == true)
        #expect(atFirstFrame == .unknown)
        #expect(followed == UndecryptableRemedies(thisMac: .unknown, keyStorage: false, noKeyStorage: true))
        #expect(end == .quit)
    }

    /// A quit asked for while the app is still launching (Quit from the Dock before the window filled) ends the run once
    /// the first frame is drawn, without starting the runtime: no request leaves and no account is owned.
    @Test func quitDuringLaunchEndsTheRunWithoutStartingTheRuntime() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        let account = try await scene.signIn()
        try await scene.join([SceneRoom(room: try RoomId("!quit:fabric.test"), name: "Quit")], in: account.key)
        let composition = scene.composition()

        // Act
        let run = scene.launch(composition)
        let progress = await composition.quit()
        await scene.runUntilFirstFrame()
        let end = await run.value
        let owned = await composition.process?.runtime.coordinator.runtime(of: account.key)

        // Assert
        #expect(progress == .stopping)
        #expect(end == .quit)
        #expect(scene.milestones.index(of: "runtimeStarted") == nil)
        #expect(scene.server.exchanges.isEmpty)
        #expect(owned == nil)
        #expect(composition.phase == .ended)
    }

    /// Whether `content` is a row awaiting decryption.
    static func isAwaitingDecryption(_ content: TimelineItemContent?) -> Bool {
        guard case .awaitingDecryption = content else {
            return false
        }
        return true
    }
}

/// The decryption results the store holds.
enum DecryptedEventCount: StoreQuery, E2EEStatement {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM decrypted_event" }
}
