import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Testing

/// N28L-19, written back after `ActivityLinesCompositionTests/refusedCarryOverIsNotRecordedAndRunsAgain` was deleted as
/// unstable (UNSTABLE-14): the carry-over of the old Show Joins and Leaves switches is recorded only once the server took
/// its edit. A refused edit leaves it unrecorded, and the next run, whose edit the server takes and sync echoes, carries
/// the conversation and records it.
///
/// The app runs the carry-over once per start, so the second run here starts only once the first run's refused edit
/// has left its lane and the composition is at rest, as at the next start. Both runs are tracked work of the scene
/// (`settled`, `begin`): the deleted test ran the second in a plain `Task`, which the scene cannot see, so the scene
/// could rest while that run's store read was still on its way and its wait failed with the edit not yet sent (a trace
/// of 2026-11-29: the read began 4 ms before the rest and ended 1 ms after it). Each step then waits for one event the
/// step itself causes, and a step that never comes fails its wait at rest.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ActivityLinesCarryOverAgainTests {
    /// Mistake: a refused carry-over is recorded as done, or the next run does not carry the conversation.
    @Test func aRefusedCarryOverRunsAgainAndIsRecordedOnceTaken() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let roomPath = ActivityLinesCompositionTests.roomPath(room)
        let syncPath = ActivityLinesCompositionTests.syncPath
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.parts.activityLinesOffered = true
            scene.parts.conversationActivityOffered = true
            scene.transport.keepAccountData(.read, pathPrefix: ActivityLinesCompositionTests.accountData)
            scene.transport.keepAccountData(.write, pathPrefix: ActivityLinesCompositionTests.accountData)
            scene.transport.answerOnce(.put, roomPath, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"no"}"#)
        }
        await open.waitUntilOwned()
        open.scene.transport.hold(.get, syncPath)
        let switches = ConversationPreferences.memory()
        switches.set(.joinsAndLeaves, of: open.rooms[0], account: open.account.key, to: false)
        let surface = open.session.surface
        let member = AccountCapabilities(access: .member, versions: .unknown(.notYetLoaded))
        let run = { await ActivityLinesCarryOver.run(for: open.account.key, switches: switches, backend: surface.activityLines, capabilities: member) }

        // Act
        let refused = await open.scene.settled { await run() }
        let markedAfterRefusal = switches.carriedActivityLines(of: open.account.key)
        _ = try await open.scene.waitForIntentStates("sync.sharedDocumentEdit", of: open.account.key, feed: surface.feed) { $0.isEmpty }
        _ = await open.scene.rest()
        let second = open.scene.begin("activityLines.carryOver.again") { await run() }
        await open.scene.settle { open.scene.transport.paths(.put, prefix: roomPath).count == 2 }
        open.scene.transport.answerOnce(.get, syncPath, status: 200, body: Self.echo(room))
        let again = await open.scene.result(of: second)
        let marked = switches.carriedActivityLines(of: open.account.key)
        let writes = open.scene.transport.paths(.put, prefix: roomPath).count
        await open.close()

        // Assert
        #expect(refused == .refused(carried: []))
        #expect(!markedAfterRefusal)
        #expect(writes == 2)
        #expect(again == .carried(rooms: [room]))
        #expect(marked)
    }

    /// A `/sync` answer whose account data for `room` is the server's copy of the carry-over's document.
    nonisolated static func echo(_ room: RoomId) -> String {
        let document = #"{"type":"app.fabric.activity_lines","content":{"v":1,"kinds":{"joins_and_leaves":"always_hide","profile_changes":"always_hide"}}}"#
        return #"{"next_batch":"s9","rooms":{"join":{""# + room.rawValue + #"":{"account_data":{"events":["# + document + "]}}}}}"
    }
}
