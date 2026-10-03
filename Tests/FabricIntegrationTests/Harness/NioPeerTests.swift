import Darwin
import Foundation
import Testing

import FabricCore
import FabricJSON
import FabricTestHarness

/// Tests of the nio base peer over JSON lines.
struct NioPeerTests {
    /// Two nio peers exchange an end-to-end encrypted message through tuwunel: the room's key travels as a
    /// to-device message, and the receiver's `room_message` event carries the decrypted body.
    @Test func nioPeersExchangeAnEncryptedMessageThroughTuwunel() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "nio")) { instance in
            // Arrange
            let aliceAccount = try await instance.registerUser(prefix: "alice")
            let bobAccount = try await instance.registerUser(prefix: "bob")
            let alice = try await NioPeer.start(account: aliceAccount, homeserver: instance.baseURL)
            let bob = try await NioPeer.start(account: bobAccount, homeserver: instance.baseURL)
            try await alice.syncOnce()
            try await bob.syncOnce()

            // Act
            let room = try await bob.createRoom(name: "secret", encryption: .encrypted, invite: [aliceAccount.userID])
            try await eventually("alice to see the invitation") { try await alice.syncOnce().invited.contains(room.rawValue) }
            try await alice.join(room)
            try await bob.syncOnce()
            try await bob.sendText("meet at noon", to: room)
            try await eventually("alice to receive the decrypted message") {
                try await alice.syncOnce()
                return alice.peer.events(named: "room_message").contains {
                    (try? $0.data.decode(String.self, at: "body")) == "meet at noon"
                }
            }
            let received = try await alice.waitForMessage(body: "meet at noon")
            await alice.stop()
            await bob.stop()

            // Assert
            #expect(try received.data.decode(String.self, at: "sender") == bobAccount.userID.rawValue)
            #expect(try received.data.decode(String.self, at: "room_id") == room.rawValue)
            #expect(try received.data.decode(Bool.self, at: "decrypted"))
        }
    }

    /// A command that fails on the server comes back as a typed counterpart failure with the Matrix error code.
    @Test func nioPeerReportsMatrixErrorsWithTheirCode() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "nio")) { instance in
            // Arrange
            let account = try await instance.registerUser(prefix: "carol")
            let peer = try await NioPeer.start(account: account, homeserver: instance.baseURL)
            try await peer.syncOnce()
            let missing = try RoomId("!nonexistent:fabric.test")

            // Act
            let failure = await #expect(throws: HarnessFailure.self) {
                try await peer.invite(account.userID, to: missing)
            }
            await peer.stop()

            // Assert
            guard case .counterpart(let counterpart) = failure else {
                Issue.record("expected a counterpart failure, got \(String(describing: failure))")
                return
            }
            #expect(counterpart.kind == "matrix")
            #expect(counterpart.errcode != nil)
            #expect(counterpart.status == 403 || counterpart.status == 404)
        }
    }

    /// A command the peer does not know is answered with `unknown_command`, and the peer keeps serving.
    @Test func nioPeerAnswersUnknownCommandsAndKeepsServing() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "nio")) { instance in
            // Arrange
            let account = try await instance.registerUser(prefix: "dave")
            let peer = try await NioPeer.start(account: account, homeserver: instance.baseURL)

            // Act
            let failure = await #expect(throws: HarnessFailure.self) {
                try await peer.peer.send("no_such_command")
            }
            let whoami = try await peer.peer.send("whoami")
            await peer.stop()

            // Assert
            guard case .counterpart(let counterpart) = failure else {
                Issue.record("expected a counterpart failure, got \(String(describing: failure))")
                return
            }
            #expect(counterpart.kind == "unknown_command")
            #expect(try whoami.decode(String.self, at: "user_id") == account.userID.rawValue)
        }
    }

    /// A module named `ext_<owner>_*.py` in an extension folder adds its command to the peer, which can use the
    /// logged-in client.
    @Test func nioPeerLoadsExtensionCommandsFromAnExtensionFolder() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "nio")) { instance in
            // Arrange
            let folder = try await HarnessPool.shared.allocateDirectory(suite: "nio-extension")
            let module = """
                async def echo(peer, args):
                    return {"echoed": args["text"], "user_id": peer.client.user_id}


                def register(peer):
                    peer.commands["ext_test_echo"] = echo
                """
            try module.write(to: folder.appending(path: "ext_test_echo.py"), atomically: true, encoding: .utf8)
            let account = try await instance.registerUser(prefix: "erin")
            let peer = try await NioPeer.start(account: account, homeserver: instance.baseURL, extensions: [folder])

            // Act
            let answer = try await peer.peer.send("ext_test_echo", ["text": "hello"])
            await peer.stop()

            // Assert
            #expect(try answer.decode(String.self, at: "echoed") == "hello")
            #expect(try answer.decode(String.self, at: "user_id") == account.userID.rawValue)
        }
    }

    /// A command sent to a peer that was killed fails with the peer's exit, and does not take the test process
    /// down with a broken pipe.
    @Test func commandToAKilledPeerFailsWithItsExit() async throws {
        try await TuwunelInstance.withInstance(InstanceVariant(suite: "nio")) { instance in
            // Arrange
            let account = try await instance.registerUser(prefix: "frank")
            let peer = try await NioPeer.start(account: account, homeserver: instance.baseURL)
            peer.peer.process.send(.kill)

            // Act
            let failure = await #expect(throws: HarnessFailure.self) { try await peer.peer.send("whoami") }

            // Assert
            guard case .processExited(let name, let exit, _) = failure else {
                Issue.record("expected processExited, got \(String(describing: failure))")
                return
            }
            #expect(name == "nio-peer")
            #expect(exit == .signaled(SIGKILL))
        }
    }
}
