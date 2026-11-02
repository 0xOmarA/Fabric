import Foundation
import Testing

import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting

/// Tests of the nio base peer over JSON lines and of the peer host it runs on (ES 1.13.2).
///
/// Only the two tests whose subject is the server's answer use one (a tenant of the process's shared tuwunel); the
/// rest give the peer an account the server never sees and an address nothing listens on (`127.0.0.1:1`), since
/// `login` with an access token sends no request and the commands they use are answered by the peer itself.
@Suite(.scratchDirectory) struct NioPeerTests {
    /// The homeserver of the peers that never reach a server: a port nothing listens on, refused at once.
    private static let unroutable = URL(string: "http://127.0.0.1:1")!

    /// An account no server knows, for a peer that sends nothing to its homeserver.
    private static func offlineAccount(_ localpart: String) throws -> TestAccount {
        TestAccount(
            userID: try UserId("@\(localpart):fabric.test"), deviceID: try DeviceId(localpart.uppercased()),
            accessToken: "unused", password: "unused")
    }

    /// Writes `source` as the extension module `name` into a fresh scratch folder and returns the folder.
    private static func extensionFolder(_ name: String, source: String) throws -> URL {
        let folder = try TestScratch.newFolder(named: "nio-extension")
        try source.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
        return folder
    }

    /// An extension whose command answers with what it was given and the peer's user, and emits a `pinged` event.
    private static let pingModule = """
        async def ping(peer, args):
            peer.emit_event("pinged", {"text": args["text"]})
            return {"echoed": args["text"], "user_id": peer.client.user_id}


        def register(peer):
            peer.commands["ext_test_ping"] = ping
        """

    /// An extension whose command never answers on its own: it parks until the peer is closed, which cancels it.
    private static let parkModule = """
        import asyncio


        async def park(peer, args):
            await asyncio.Event().wait()


        def register(peer):
            peer.commands["ext_test_park"] = park
        """

    /// A command that fails on the server comes back as a typed counterpart failure with the Matrix error code and
    /// the HTTP status the server answered: an invitation into a room that does not exist is forbidden.
    @Test func nioPeerReportsMatrixErrorsWithTheirCode() async throws {
        // Arrange
        let tenant = try await ServerFarm.shared.tenant()
        let account = try await tenant.registerUser(prefix: "carol")
        let peer = try await NioPeer.start(account: account, homeserver: tenant.serverURL)
        let missing = try RoomId("!nonexistent:\(tenant.serverName)")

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
        #expect(counterpart.kind == .matrix)
        #expect(counterpart.errcode == "M_FORBIDDEN")
        #expect(counterpart.status == 403)
    }

    /// A command the peer does not know is answered with `unknown_command`, and the peer keeps serving.
    @Test func nioPeerAnswersUnknownCommandsAndKeepsServing() async throws {
        // Arrange
        let account = try Self.offlineAccount("dave")
        let peer = try await NioPeer.start(account: account, homeserver: Self.unroutable)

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
        #expect(counterpart.kind == .unknownCommand)
        #expect(try whoami.decode(String.self, at: "user_id") == account.userID.rawValue)
    }

    /// A module named `ext_<owner>_*.py` in an extension folder adds its command to the peer, which can use the
    /// logged-in client.
    @Test func nioPeerLoadsExtensionCommandsFromAnExtensionFolder() async throws {
        // Arrange
        let folder = try Self.extensionFolder("ext_test_ping.py", source: Self.pingModule)
        let account = try Self.offlineAccount("erin")
        let peer = try await NioPeer.start(account: account, homeserver: Self.unroutable, extensions: [folder])

        // Act
        let answer = try await peer.peer.send("ext_test_ping", ["text": "hello"])
        await peer.stop()

        // Assert
        #expect(try answer.decode(String.self, at: "echoed") == "hello")
        #expect(try answer.decode(String.self, at: "user_id") == account.userID.rawValue)
    }

    /// Ten nio peers of one test process run in one Python interpreter, the shared host launched once, whose
    /// bytecode cache is the machine's (`HarnessEnvironment.cacheDirectory`); each peer still answers as its own user.
    @Test func tenNioPeersOfOneTestProcessRunInOneSharedInterpreter() async throws {
        // Arrange
        let accounts = try (1...10).map { try Self.offlineAccount("ten\($0)") }
        let expectedCache = HarnessEnvironment.current.cacheDirectory.appending(path: "pycache", directoryHint: .isDirectory)

        // Act
        var peers: [NioPeer] = []
        for account in accounts {
            peers.append(try await NioPeer.start(account: account, homeserver: Self.unroutable))
        }
        var users: [String] = []
        for peer in peers {
            users.append(try await peer.peer.send("whoami").decode(String.self, at: "user_id"))
        }
        let host = try await PeerHost.shared()
        let launches = await PeerHost.sharedLaunches()
        for peer in peers {
            await peer.stop()
        }

        // Assert
        #expect(Set(peers.map(\.placement.processIdentifier)) == [host.process.processIdentifier])
        #expect(launches == 1)
        #expect(Set(peers.map(\.placement.name)).count == 10)
        #expect(users == accounts.map(\.userID.rawValue))
        #expect(peers.allSatisfy { $0.placement.bytecodeCache.path(percentEncoded: false) == expectedCache.path(percentEncoded: false) })
    }

    /// An extension folder's modules load into the host once: the first peer naming the folder loads its module, a
    /// second peer naming it loads nothing, and both have its command.
    @Test func extensionFolderLoadsOnceHoweverManyPeersNameIt() async throws {
        // Arrange
        let folder = try Self.extensionFolder("ext_test_ping.py", source: Self.pingModule)
        let first = try await NioPeer.start(account: try Self.offlineAccount("once1"), homeserver: Self.unroutable, extensions: [folder])

        // Act
        let second = try await NioPeer.start(account: try Self.offlineAccount("once2"), homeserver: Self.unroutable, extensions: [folder])
        let firstAnswer = try await first.peer.send("ext_test_ping", ["text": "a"])
        let secondAnswer = try await second.peer.send("ext_test_ping", ["text": "b"])
        await first.stop()
        await second.stop()

        // Assert
        #expect(first.placement.loadedExtensions.map(\.lastPathComponent) == ["ext_test_ping.py"])
        #expect(second.placement.loadedExtensions.isEmpty)
        #expect(try firstAnswer.decode(String.self, at: "user_id") == "@once1:fabric.test")
        #expect(try secondAnswer.decode(String.self, at: "user_id") == "@once2:fabric.test")
    }

    /// An event of one peer on the shared host reaches only that peer: the host writes it before the answer of the
    /// command that caused it, so once the answer is in, the other peer would already hold the event if it were
    /// routed there.
    @Test func eventOfOneHostedPeerReachesOnlyThatPeer() async throws {
        // Arrange
        let folder = try Self.extensionFolder("ext_test_ping.py", source: Self.pingModule)
        let sender = try await NioPeer.start(account: try Self.offlineAccount("ping1"), homeserver: Self.unroutable, extensions: [folder])
        let bystander = try await NioPeer.start(account: try Self.offlineAccount("ping2"), homeserver: Self.unroutable, extensions: [folder])

        // Act
        _ = try await sender.peer.send("ext_test_ping", ["text": "only mine"])
        let senderEvents = sender.peer.events(named: "pinged")
        let bystanderEvents = bystander.peer.events(named: "pinged")
        await sender.stop()
        await bystander.stop()

        // Assert
        #expect(try senderEvents.map { try $0.data.decode(String.self, at: "text") } == ["only mine"])
        #expect(bystanderEvents.isEmpty)
    }

    /// A closed peer fails every later command with `peerClosed` and its store folder is gone, while its host keeps
    /// serving the peer still open on it.
    @Test func closedPeerFailsLaterCommandsWhileItsHostServesTheOthers() async throws {
        // Arrange
        let host = try await PeerHost.launch()
        let closed = try await NioPeer.start(account: try Self.offlineAccount("gone"), homeserver: Self.unroutable, on: host)
        let open = try await NioPeer.start(account: try Self.offlineAccount("kept"), homeserver: Self.unroutable, on: host)

        // Act
        await closed.stop()
        let failure = await #expect(throws: HarnessFailure.self) {
            try await closed.peer.send("whoami")
        }
        let storeRemains = FileManager.default.fileExists(atPath: closed.placement.store.path(percentEncoded: false))
        let whoami = try await open.peer.send("whoami")
        let openPeers = host.openPeers
        await host.stop()

        // Assert
        #expect(failure == .peerClosed(name: closed.placement.name))
        #expect(!storeRemains)
        #expect(try whoami.decode(String.self, at: "user_id") == "@kept:fabric.test")
        #expect(openPeers == 1)
    }

    /// A background sync that fails is reported as a `sync_failed` event and is not retried on a timer: the loop
    /// rests (a `status` command, which wakes nothing, sees it resting after one failure) until the next command,
    /// which starts the next sync.
    @Test func failedBackgroundSyncIsReportedAndRetriedOnlyOnTheNextCommand() async throws {
        // Arrange
        let peer = try await NioPeer.start(account: try Self.offlineAccount("frank"), homeserver: Self.unroutable)
        _ = try await peer.peer.send("start_sync", ["timeout_ms": 0])

        // Act
        let first = try await peer.peer.waitForEvent(named: "sync_failed")
        let resting = try await peer.peer.send("status")
        _ = try await peer.peer.send("whoami")
        let second = try await peer.peer.waitForEvent(named: "sync_failed") { (try? $0.decode(Int.self, at: "attempt")) == 2 }
        _ = try await peer.peer.send("stop_sync")
        await peer.stop()

        // Assert
        #expect(try first.data.decode(Int.self, at: "attempt") == 1)
        #expect(try first.data.decode(String.self, at: "kind") == "ClientConnectorError")
        #expect(try resting.decode(String.self, at: "sync_state") == "resting")
        #expect(try resting.decode(Int.self, at: "sync_failures") == 1)
        #expect(try second.data.decode(String.self, at: "kind") == "ClientConnectorError")
    }

    /// The pending waits of two peers on one host name their own peer, not the host's process they share: each
    /// peer counts its command ids on its own, so alice's and bob's parked commands are both command 3, and only the
    /// peer's name lets a hang report say which one hung.
    @Test func pendingWaitsOfTwoHostedPeersNameTheirOwnPeer() async throws {
        // Arrange
        let folder = try Self.extensionFolder("ext_test_park.py", source: Self.parkModule)
        let alice = try await NioPeer.start(account: try Self.offlineAccount("alice"), homeserver: Self.unroutable, extensions: [folder])
        let bob = try await NioPeer.start(account: try Self.offlineAccount("bob"), homeserver: Self.unroutable, extensions: [folder])
        let own = RunningTest.test(id: String(describing: try #require(Test.current).id))
        let parked = [alice, bob].map { nio in Task { try await nio.peer.send("ext_test_park") } }
        let watching = [alice, bob].map { nio in Task { try await nio.peer.waitForEvent(named: "never_sent") } }

        // Act
        var seen: [PendingWait] = []
        for _ in 0..<4 {
            let numbers = Set(seen.map(\.number))
            seen.append(await PendingWaits.shared.sighting { $0.test == own && !numbers.contains($0.number) })
        }
        parked.forEach { $0.cancel() }
        watching.forEach { $0.cancel() }
        for task in parked { _ = await task.result }
        for task in watching { _ = await task.result }
        await alice.stop()
        await bob.stop()

        // Assert
        #expect(Set(seen.map(\.awaits)) == [
            "\(alice.placement.name) to answer ext_test_park (command 3)", "\(alice.placement.name) event never_sent (from event 0)",
            "\(bob.placement.name) to answer ext_test_park (command 3)", "\(bob.placement.name) event never_sent (from event 0)",
        ])
        #expect(alice.placement.name.hasSuffix(":@alice:fabric.test"))
        #expect(bob.placement.name.hasSuffix(":@bob:fabric.test"))
    }

    /// A peer opened on a host of its own runs in another interpreter than the shared host's, and when its host
    /// ends, its next command fails with that host's exit.
    @Test func peerOnAHostOfItsOwnRunsApartAndEndsWithThatHost() async throws {
        // Arrange
        let host = try await PeerHost.launch()
        let apart = try await NioPeer.start(account: try Self.offlineAccount("apart"), homeserver: Self.unroutable, on: host)
        let shared = try await PeerHost.shared()

        // Act
        await host.stop()
        let failure = await #expect(throws: HarnessFailure.self) {
            try await apart.peer.send("whoami")
        }

        // Assert
        #expect(apart.placement.processIdentifier == host.process.processIdentifier)
        #expect(apart.placement.processIdentifier != shared.process.processIdentifier)
        guard case .processExited(let name, let exit, _) = failure else {
            Issue.record("expected the host's exit, got \(String(describing: failure))")
            return
        }
        #expect(name == "nio-peer-host")
        #expect(exit == .exited(0))
    }

    /// Two nio peers exchange an end-to-end encrypted message through tuwunel: the room's key travels as a
    /// to-device message, and the receiver's `room_message` event carries the decrypted body. Each step reads what
    /// the previous one wrote on the same server, so one sync shows it.
    @Test func nioPeersExchangeAnEncryptedMessageThroughTuwunel() async throws {
        // Arrange
        let tenant = try await ServerFarm.shared.tenant()
        let aliceAccount = try await tenant.registerUser(prefix: "alice")
        let bobAccount = try await tenant.registerUser(prefix: "bob")
        let alice = try await NioPeer.start(account: aliceAccount, homeserver: tenant.serverURL)
        let bob = try await NioPeer.start(account: bobAccount, homeserver: tenant.serverURL)
        try await alice.syncOnce()
        try await bob.syncOnce()

        // Act
        let room = try await bob.createRoom(name: "secret", encryption: .encrypted, invite: [aliceAccount.userID])
        let invited = try await alice.syncOnce().invited
        try await alice.join(room)
        try await bob.syncOnce()
        try await bob.sendText("meet at noon", to: room)
        try await alice.syncOnce()
        let received = alice.peer.events(named: "room_message").filter {
            (try? $0.data.decode(String.self, at: "body")) == "meet at noon"
        }
        await alice.stop()
        await bob.stop()

        // Assert
        #expect(invited == [room.rawValue])
        #expect(received.count == 1)
        #expect(try received.first?.data.decode(String.self, at: "sender") == bobAccount.userID.rawValue)
        #expect(try received.first?.data.decode(String.self, at: "room_id") == room.rawValue)
        #expect(try received.first?.data.decode(Bool.self, at: "decrypted") == true)
    }

    /// The aiortc call peer's Matrix transport builds the nio base peer in its own process, outside the peer host,
    /// launched as `MatrixCallPeer` launches it: `login` answers through the base peer, and the base peer's own
    /// events leave on the call peer's output, so a background sync against an address nothing listens on comes
    /// back as `sync_failed`.
    @Test func callPeerOfTheMatrixTransportHostsTheNioPeerInItsOwnProcess() async throws {
        // Arrange
        let account = try Self.offlineAccount("caller")
        let environment = HarnessEnvironment.current
        let folder = try TestScratch.newFolder(named: "call-peer")
        let script = environment.peersDirectory.appending(path: "calls/call_peer.py", directoryHint: .notDirectory)
        let process = try ManagedProcess.launch(
            ProcessSpec(
                name: "call-peer", executable: environment.python,
                arguments: [script.path(percentEncoded: false), "--transport", "matrix", "--user", account.userID.rawValue],
                environment: ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": folder.path(percentEncoded: false)],
                logFile: folder.appending(path: "call-peer.log", directoryHint: .notDirectory), input: .commands, output: .lines))
        let peer = JSONLinePeer(process: process)

        // Act
        let login = try await peer.send(
            "login",
            [
                "homeserver": .string(Self.unroutable.absoluteString), "user_id": .string(account.userID.rawValue),
                "device_id": .string(account.deviceID.rawValue), "access_token": .string(account.accessToken),
            ])
        _ = try await peer.send("start_sync", ["timeout_ms": 0])
        let failed = try await peer.waitForEvent(named: "sync_failed")
        _ = try await peer.send("stop_sync")
        await peer.stop()

        // Assert
        #expect(try login.decode(String.self, at: "user_id") == account.userID.rawValue)
        #expect(try failed.data.decode(Int.self, at: "attempt") == 1)
        #expect(try failed.data.decode(String.self, at: "kind") == "ClientConnectorError")
    }
}
