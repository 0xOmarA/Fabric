import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// Following a Room Settings edit through the production composition (W14.10; CR-W12-100): `sync.editSharedDocument`
/// deletes a succeeded row, and so does a cancel, so the follower tells them apart by the edit's echo
/// (`shared_document_pending`), which only the kind's settlement deletes, once the edit is known to have been imported
/// (a read found it, or its tombstone shows it). The scene's wire answers what each test scripts and nothing else; the
/// same edits run against tuwunel in `PowerLevelAndServerACLCapabilityTests`.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomSettingsFollowCompositionTests {
    /// Power levels in which the account is an admin.
    static let ownPower = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":100}}"#)

    /// A power-level edit cancelled before its request left (the scene's wire answers nothing, so it waits at its first
    /// read) ends withdrawn, though no read of the follower ever found its row: its echo stays in the store.
    @Test func cancelledPowerLevelEditEndsWithdrawnByItsEcho() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0], state: [0: [Self.ownPower]])
        await open.waitUntilOwned()
        let surface = open.session.surface
        let settings = surface.admin.roomSettings
        let outcome = await settings.setLevel(.user(RoomSettingsAdminCompositionTests.carol), to: try PowerLevel(50), in: open.rooms[0])
        guard case .queued(let change) = outcome else {
            Issue.record("the promotion was \(outcome)")
            await open.close()
            return
        }
        try await Self.untilImported(change.intent, in: open)
        let runtime = try #require(await surface.owner.runtime())
        let control = IntentControl(kinds: runtime.kinds)

        // Act
        let cancelled = try await surface.owner.write { txn throws(StoreFailure) in try control.cancel(change.intent, in: &txn) }
        let end = await settings.follow(change)
        await open.close()

        // Assert
        #expect(cancelled == .cancelled)
        #expect(end == .withdrawn)
    }

    /// A power-level edit the server took, followed only once it settled (its `PUT` sent, its row and echo row gone, so
    /// no read of the follower ever found it), ends accepted: either its tombstone shows it was imported, or sync's
    /// echo of the levels, an event newer than the one stored when the edit was recorded, shows Carol at 50.
    @Test func powerLevelEditSettledBeforeItIsFollowedEndsAccepted() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, crowdedIn: [0], state: [0: [Self.ownPower]]) { scene, _ in
            Self.script(scene.transport)
        }
        await open.waitUntilOwned()
        let settings = open.session.surface.admin.roomSettings
        let outcome = await settings.setLevel(.user(RoomSettingsAdminCompositionTests.carol), to: try PowerLevel(50), in: open.rooms[0])
        guard case .queued(let change) = outcome else {
            Issue.record("the promotion was \(outcome)")
            await open.close()
            return
        }
        try await Self.untilSettled(change.intent, in: open)

        // Act
        let end = await settings.follow(change)
        let writes = open.scene.transport.requests(.put, Self.levelsPath).count
        await open.close()

        // Assert
        #expect(writes == 1)
        #expect(end == .accepted)
    }

    /// The path of the room's power levels.
    static let levelsPath = "/_matrix/client/v3/rooms/!room0:fabric.test/state/m.room.power_levels/"

    /// The levels with Carol at 50, as the server holds them once the edit is written.
    static let levelsWithCarol = #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":100,"@carol:fabric.test":50}}"#

    /// Scripts the server: an empty `/sync`, so the account is online, and the room's power levels, without Carol until
    /// the write starts and with her at 50 from then on, both on reading them and in the room's timeline of every later
    /// `/sync`; the write succeeds.
    static func script(_ transport: CountingTransport) {
        transport.answer(.get, "/_matrix/client/v3/sync", status: 200, body: #"{"next_batch":"s-levels"}"#)
        transport.answer(.get, levelsPath, status: 200, body: #"{"users":{"@alice:fabric.test":100,"@me:fabric.test":100}}"#)
        transport.answer(.put, levelsPath, status: 200, body: #"{"event_id":"$levels-written:fabric.test"}"#)
        transport.answer(.get, levelsPath, status: 200, body: levelsWithCarol, onceStarted: .put, levelsPath)
        let echo =
            #"{"event_id":"$levels-written:fabric.test","type":"m.room.power_levels","state_key":"","sender":"@me:fabric.test","origin_server_ts":1700000500000,"content":\#(levelsWithCarol)}"#
        transport.answer(
            .get, "/_matrix/client/v3/sync", status: 200,
            body: #"{"next_batch":"s-levels-written","rooms":{"join":{"!room0:fabric.test":{"timeline":{"events":[\#(echo)],"limited":false}}}}}"#,
            onceStarted: .put, levelsPath)
    }

    /// Returns once the edit `intent` settled: its `PUT` was sent, and neither its row nor its echo row is stored (which
    /// before the `PUT` would also hold before its import), read now and after each commit of the window's feed.
    static func untilSettled(_ intent: IntentID, in open: OpenWindow) async throws {
        let readers = try open.scene.readers(of: open.account.key)
        let transport = open.scene.transport
        let path = levelsPath
        let settled = await CommitWait.until(feed: open.session.surface.feed) { () async -> Bool? in
            guard !transport.requests(.put, path).isEmpty else {
                return nil
            }
            let done = try? await readers.read { snapshot throws(StoreFailure) -> Bool in
                guard case .noRow = try IntentRecords.header(of: intent, in: snapshot) else {
                    return false
                }
                return try !SharedDocumentPending.holdsEcho(of: intent, in: snapshot)
            }.value
            return done == true ? true : nil
        }
        try #require(settled != nil)
    }

    /// Returns once the store holds `intent`, read now and after each commit of the window's feed: the command is in the
    /// inbox once its producer returned, so the owner's import always comes.
    static func untilImported(_ intent: IntentID, in open: OpenWindow) async throws {
        let readers = try open.scene.readers(of: open.account.key)
        let imported = await CommitWait.until(feed: open.session.surface.feed) { () async -> Bool? in
            let found = try? await readers.read { snapshot throws(StoreFailure) -> Bool in
                guard case .found = try IntentRecords.header(of: intent, in: snapshot) else {
                    return false
                }
                return true
            }.value
            return found == true ? true : nil
        }
        try #require(imported != nil)
    }
}
