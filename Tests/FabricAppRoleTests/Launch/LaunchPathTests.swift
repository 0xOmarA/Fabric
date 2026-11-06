import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricE2EE
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricUI
import Foundation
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

        // Act
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let requestsAtFirstFrame = scene.requestsAtMilestones.requests(at: "firstFrame")
        let roomsAtFirstFrame = composition.window?.session?.list.displayed.count
        let encryptedRow = composition.window?.timeline.displayed.first { $0.id == .item(.event(encrypted)) }?.content
        let decryptedAtFirstFrame = try await scene.read(account.key) { snapshot throws(StoreFailure) in
            try snapshot.query(DecryptedEventCount.all, NoBindings()).first ?? -1
        }
        await scene.settle { scene.milestones.index(of: "runtimeStarted") != nil && !scene.serverRequests.isEmpty }
        let order = (scene.milestones.index(of: "firstFrame"), scene.milestones.index(of: "runtimeStarted"))
        let requestsAfter = scene.serverRequests.count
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

    /// ES-B1: a launch on ten pages of cached rooms (and, as a reference, on just over one page) draws its first frame
    /// with exactly one page of rooms, zero requests at the wire and zero decryption results in the store, and the
    /// statements the process prepared and holds at that frame are the same at both sizes: the launch runs a fixed list
    /// of statements, whatever the account holds.
    @Test func firstFrameOnTenPagesOfRoomsShowsOnePageWithTheSameStatementsAndNoRequest() async throws {
        // Arrange
        let small = RoomListModel.pageRows + 10
        let large = 10 * small

        // Act
        let reference = try await LaunchWork.launch(onRooms: small)
        let measured = try await LaunchWork.launch(onRooms: large)

        // Assert
        #expect(reference.roomsShown == RoomListModel.pageRows)
        #expect(reference.statements > 0)
        #expect(measured == reference)
        #expect(measured.requests == 0)
        #expect(measured.decryptions == 0)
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
        #expect(scene.serverRequests.isEmpty)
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

/// What one launch did by its first frame: the rooms its list showed, the requests that left, the decryption
/// results in the store and the SQLite statements the process held.
struct LaunchWork: Equatable {
    /// Rooms in the list at the first frame.
    let roomsShown: Int
    /// Requests at the wire by the first frame.
    let requests: Int
    /// Decryption results in the store at the first frame.
    let decryptions: Int64
    /// Statements live in the process's census at the first frame.
    let statements: Int

    /// Launches the app on an account of `count` cached rooms, each with a latest message, and counts its first frame.
    @MainActor
    static func launch(onRooms count: Int) async throws -> LaunchWork {
        let scene = try AppScene(wire: .homeserver)
        let account = try await scene.signIn()
        let rooms = try (0..<count).map { SceneRoom(room: try RoomId("!work\($0):fabric.test"), name: "Room \($0)") }
        try await scene.join(rooms, in: account.key)
        try await scene.sync(
            rooms.map { .text("$last-\($0.room.rawValue.dropFirst().prefix { $0 != ":" }):fabric.test", in: $0.room, body: "latest message", at: 1_700_000_100_000) },
            in: account.key)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let work = LaunchWork(
            roomsShown: composition.window?.session?.list.displayed.count ?? 0, requests: scene.requestsAtMilestones.requests(at: "firstFrame") ?? -1,
            decryptions: try await scene.read(account.key) { snapshot throws(StoreFailure) in try snapshot.query(DecryptedEventCount.all, NoBindings()).first ?? -1 },
            statements: scene.statementsAtMilestones.requests(at: "firstFrame") ?? -1)
        _ = await scene.quit(composition, run: run)
        composition.window?.close()
        return work
    }
}

/// The decryption results the store holds.
enum DecryptedEventCount: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM decrypted_event" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
