import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Commands between `FabricHost` processes (backbone 4.2, 4.3; C32): a command is durable once the inbox committed it,
/// whatever happens to the process that wrote it, and an import is exactly once however often the rows are read.
@Suite(.serialized, .scratchDirectory)
struct CommandDurabilitySystemTests {
    /// BB-A11 (full variant): the owning agent is frozen, at a moment it holds no lock the app's startup needs
    /// (`QuietStop`), so nothing imports; an app host, waiting for a yield it will
    /// never get, writes three sends to the inbox and is killed. The agent continues, an app launches and owns: the
    /// server holds the three messages once each, in submission order, each with the transaction ID its command carried.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func commandsSurviveKillBeforeImport() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signIn("durable", through: agent)
            try await agent.waitForOwning(account.key)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            try await agent.stopHoldingNoLock(QuietStop.locks(of: account, in: scenario))
            let writer = try await scenario.launch(.app)
            try await writer.waitForState("observing", of: account.key)
            var transactions: [String] = []
            for index in 1...3 {
                transactions.append(try await writer.submitText("durable-\(index)", to: room, account: account.key))
            }

            // Act
            try await writer.kill()
            try await agent.controller.resume()
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(account.key, timeout: .seconds(90))
            let sent = try await eventuallyFinds("the three messages reach the server", timeout: .seconds(60)) {
                let events = try await scenario.serverMessages(in: room, as: account.user).filter { event in
                    (try? event.decode(String.self, at: "sender")) == account.user.userID.rawValue
                        && (try? event.decode(String.self, at: "type")) == "m.room.message"
                }
                return events.count >= 3 ? events : nil
            }
            try await app.waitForOwning(account.key)

            // Assert
            #expect(sent.compactMap { try? $0.member("content").decode(String.self, at: "body") } == ["durable-1", "durable-2", "durable-3"])
            #expect(sent.compactMap { try? $0.member("unsigned").decode(String.self, at: "transaction_id") } == transactions)
        }
    }

    /// BB-A25 (full variant): the owning app is frozen while the agent, standing by, writes a send and a room creation
    /// to the inbox; `sqlite3` then holds the inbox's write lock, so after the app imports both, its delete of the rows
    /// fails (its own log says the rows stay). Both intents succeed (the send's row is deleted, the room creation's
    /// kept for display as succeeded, DC 12.1); the app is killed, the lock
    /// released, and the agent takes over and re-reads both rows: it creates nothing, so the server holds the message
    /// once and the user is in one such room, and the room's send queue is empty (no stuck echo). The inbox rows are
    /// counted by the system's `sqlite3`.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func reimportAfterSucceededIntentCreatesNothing() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signIn("reimport", through: agent)
            try await agent.waitForOwning(account.key)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let app = try await scenario.launch(.app)
            let first = try await app.waitForOwning(account.key)
            try await app.controller.stop()
            try await agent.submitText("exactly once", to: room, account: account.key)
            try await agent.command("submit", ["account": .string(account.key.rawValue), "createRoom": ["name": "bb-a25"]])
            let inbox = scenario.root.appending(path: "accounts/" + account.key.rawValue + "/inbox.sqlite", directoryHint: .notDirectory)
            let lock = try await DatabaseWriteLock.take(inbox, folder: scenario.folder)
            try await app.controller.resume()
            try await eventually("both intents succeed", timeout: .seconds(120), interval: .milliseconds(200)) {
                let sent = try await scenario.serverMessages(in: room, as: account.user).contains { event in
                    (try? event.member("content").decode(String.self, at: "body")) == "exactly once"
                }
                let rooms = try await scenario.joinedRooms(named: "bb-a25", as: account.user).count
                let live = try await app.liveIntentKinds(of: account.key)
                return sent && rooms == 1 && !live.contains("sync.sendRoomEvent") && !live.contains("sync.createRoom")
            }
            let failedDeletes = try await eventuallyFinds("the app logs the failed inbox delete", timeout: .seconds(60), interval: .seconds(1)) {
                let lines = try HostLog.messages(of: app.pid, containing: "imported commands stay in the inbox")
                return lines.isEmpty ? nil : lines
            }
            let rowsLeft = try DatabaseWriteLock.rowCount(of: "command", in: inbox)

            // Act
            try await app.kill()
            await lock.release()
            let generation = try await agent.waitForOwning(account.key, after: first)
            try await eventually("the agent reads the rows again and deletes them", timeout: .seconds(60), interval: .milliseconds(200)) {
                try DatabaseWriteLock.rowCount(of: "command", in: inbox) == 0
            }
            let messages = try await scenario.serverMessages(in: room, as: account.user).filter { event in
                (try? event.member("content").decode(String.self, at: "body")) == "exactly once"
            }
            let rooms = try await scenario.joinedRooms(named: "bb-a25", as: account.user)
            let queue = try await agent.probe("outgoing", account: account.key, room: room).member("items").elements()
            let intents = try await agent.liveIntentKinds(of: account.key)

            // Assert
            #expect(!failedDeletes.isEmpty)
            #expect(rowsLeft == 2)
            #expect(generation == first + 1)
            #expect(messages.count == 1)
            #expect(rooms.count == 1)
            #expect(queue.isEmpty)
            #expect(!intents.contains("sync.sendRoomEvent"))
            #expect(!intents.contains("sync.createRoom"))
        }
    }
}

extension SystemHost {
    /// The kinds of `account`'s intents that are still live (pending, awaiting observation or parked); settled rows
    /// a kind keeps for display are not live.
    func liveIntentKinds(of account: AccountKey) async throws -> [String] {
        try await probe("intents", account: account).member("intents").elements().compactMap { intent in
            guard let state = try? intent.decode(Int64.self, at: "state"), (1...3).contains(state) else {
                return nil
            }
            return try? intent.decode(String.self, at: "kind")
        }
    }
}

extension SystemScenario {
    /// The rooms `user` is joined to whose name is `name`, as the server answers.
    func joinedRooms(named name: String, as user: TestAccount) async throws -> [RoomId] {
        let joined = try await instance.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/joined_rooms"), as: user)
            .requiring(status: 200..<300, path: "joined_rooms")
        var matching: [RoomId] = []
        for room in try joined.document().root.decode([RoomId].self, at: "joined_rooms") {
            let state = try await instance.request(
                RawAdminRequest(method: .get, path: "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.name/"), as: user)
            if (try? state.document().root.decode(String.self, at: "name")) == name {
                matching.append(room)
            }
        }
        return matching
    }
}
