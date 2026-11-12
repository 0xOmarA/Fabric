import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// How the window reads a forget's end from the store (`RoomForgotten`, DC 10.5): the forget's intent is deleted in
/// the transaction that records the server's answer, ends the room's hold and schedules the room's history for
/// deletion, and a later import pass prunes the import's tombstone, so a follower that reads late finds no trace of
/// the intent at all. A room the account left on another device, or opened from a link or a search, has no hold before
/// the forget either, and a forget still waiting in the command inbox has no intent row: the hold counts only for a
/// room that was held when the forget was submitted, and while the intent is stored its state decides.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RoomForgottenTests {
    /// A room the account left itself has no hold. A forget of it still in the inbox (no row, no tombstone) has not
    /// ended, though the room shows no hold; it took effect once the settlement's mark for the room's history is stored,
    /// or once it was seen imported and is gone with the room not held.
    @Test func aForgetStillInTheInboxHasNotEndedForARoomWithNoHold() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn().key
        let room = try RoomId("!room0:fabric.test")
        try await scene.join([SceneRoom(room: room, name: "Room 0")], in: account)
        try await scene.leave(room, sender: AppScene.me, reason: nil, in: account)
        let start = try await scene.read(account) { snapshot throws(StoreFailure) in try RoomForgotten.start(of: room, user: AppScene.me, in: snapshot) }
        let effect = RoomForgotten(room: room, user: AppScene.me, intent: IntentID.random(), start: start)
        let waiting = try await scene.read(account) { snapshot throws(StoreFailure) in
            (holds: try effect.holds(in: snapshot), rowless: try effect.endWithoutRow(.notYetImported, in: snapshot), imported: try effect.endWithoutRow(.imported, in: snapshot))
        }

        // Act
        try await scene.writeAsOwner(of: account, projections: true) { txn throws(StoreFailure) in
            try ForgottenRooms.schedule(room, in: &txn)
        }
        let settled = try await scene.read(account) { snapshot throws(StoreFailure) in try effect.holds(in: snapshot) }

        // Assert
        #expect(start == .notHeld)
        #expect(waiting.holds == false)
        #expect(waiting.rowless == .notEnded)
        #expect(waiting.imported == .settled)
        #expect(settled)
    }

    /// For a room held when the forget was submitted, the hold's end shows the forget took effect however late the
    /// follower reads (no row, no tombstone); while the room is still held an imported forget gone from the store was
    /// withdrawn, and one not yet imported has not ended.
    @Test func aForgetOfAHeldRoomEndsByTheRoomsHold() async throws {
        // Arrange
        let scene = try AppScene()
        let account = try await scene.signIn().key
        let room = try RoomId("!room0:fabric.test")
        try await scene.join([SceneRoom(room: room, name: "Room 0")], in: account)
        try await scene.leave(room, sender: AppScene.alice, reason: nil, in: account)
        let start = try await scene.read(account) { snapshot throws(StoreFailure) in try RoomForgotten.start(of: room, user: AppScene.me, in: snapshot) }
        let effect = RoomForgotten(room: room, user: AppScene.me, intent: IntentID.random(), start: start)
        let whileHeld = try await scene.read(account) { snapshot throws(StoreFailure) in
            (holds: try effect.holds(in: snapshot), ends: [try effect.endWithoutRow(.imported, in: snapshot), try effect.endWithoutRow(.notYetImported, in: snapshot)])
        }

        // Act
        try await scene.writeAsOwner(of: account, projections: true) { txn throws(StoreFailure) in
            try HeldRooms.release(room, in: &txn)
        }
        let afterRelease = try await scene.read(account) { snapshot throws(StoreFailure) in try effect.holds(in: snapshot) }

        // Assert
        #expect(start == .held)
        #expect(whileHeld.holds == false)
        #expect(whileHeld.ends == [.withdrawn, .notEnded])
        #expect(afterRelease)
    }

    /// Over a held conversation, a forget whose request is still in flight (its intent row stored, pending) is not read
    /// as taken when the room's hold ends otherwise (the user joined it again from another device): the row's state
    /// decides, so the server's later refusal is shown and the conversation stays shown.
    @Test func aForgetInFlightIsNotTakenWhenTheHoldEndsOtherwise() async throws {
        // Arrange
        let path = "/_matrix/client/v3/rooms/!room1:fabric.test/forget"
        let room = try RoomId("!room1:fabric.test")
        let open = try await OpenWindow.launch(rooms: 2) { scene, account in
            try await scene.leave(room, sender: AppScene.alice, reason: nil, in: account.key)
        }
        await open.waitUntilOwned()
        open.scene.transport.hold(.post, path)
        try await open.show(room, expecting: .held)
        open.scene.prompts.confirmation = .confirmed
        let join =
            #"{"next_batch":"s9","rooms":{"join":{"!room1:fabric.test":{"timeline":{"events":[{"event_id":"$back:fabric.test","type":"m.room.member","state_key":"@me:fabric.test","sender":"@me:fabric.test","origin_server_ts":1700000500000,"content":{"membership":"join"}}],"limited":false}}}}}"#

        // Act
        open.window.perform(.forgetConversation)
        await open.scene.transport.waitForRequests(1, .post, prefix: path)
        open.scene.transport.answerOnce(.get, AppSceneRestTests.syncPath, status: 200, body: join)
        await open.scene.settle(untilAsync: {
            (try? await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
                try RoomFacts(account: AppScene.me).hold(of: room, in: snapshot) == .notHeld
            }) == true
        })
        _ = await open.scene.rest()
        let shownWhileInFlight = open.session.shownRoom
        open.scene.transport.answerOnce(.post, path, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"No"}"#)
        await open.scene.settle { !open.scene.prompts.informations.isEmpty }
        let told = open.scene.prompts.informations
        await open.close()

        // Assert
        #expect(shownWhileInFlight == room)
        #expect(told.count == 1)
    }

    /// Over a conversation the account left on another device and opens again (no hold), a confirmed forget the server
    /// refuses is followed through its real intent row: the window says why and keeps showing the conversation, rather
    /// than reading the forget as taken before the server answered.
    @Test func aRefusedForgetOfARoomWithNoHoldSaysWhy() async throws {
        // Arrange
        let path = "/_matrix/client/v3/rooms/!room1:fabric.test/forget"
        let room = try RoomId("!room1:fabric.test")
        let open = try await OpenWindow.launch(rooms: 2) { scene, account in
            try await scene.leave(room, sender: AppScene.me, reason: nil, in: account.key)
        }
        open.scene.transport.answer(.post, path, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"No"}"#)
        try await open.show(room, expecting: .held)
        let hold = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try RoomFacts(account: AppScene.me).hold(of: room, in: snapshot) == .notHeld
        }
        open.scene.prompts.confirmation = .confirmed

        // Act
        open.window.perform(.forgetConversation)
        await open.scene.settle { open.scene.transport.count(.post, path) == 1 && !open.scene.prompts.informations.isEmpty }
        await open.commandsSettled()
        let told = open.scene.prompts.informations
        let shown = open.session.shownRoom
        await open.close()

        // Assert
        #expect(hold)
        #expect(told.count == 1)
        #expect(shown == room)
    }
}
