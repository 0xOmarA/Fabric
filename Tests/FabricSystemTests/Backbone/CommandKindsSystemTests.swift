import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Commands of a kind the running build does not know (backbone 4.2, 4.3; DC 5.6): the row waits in the inbox, in its
/// lane, until a build that knows it imports it, and only its own lane waits.
@Suite(.serialized, .scratchDirectory)
struct CommandKindsSystemTests {
    /// The part of BB-A30 a single build can show: a command of a kind this build does not know is written to room R's
    /// lane, followed by a known send in R and a send in room S. The S send goes out (and a second S send after it), the
    /// R send does not, both R rows stay in the inbox and the R send was not imported (no `outgoing` row). The rest of BB-A30 (a newer
    /// build importing and sending both R rows, an older build's reply, the intent payload-version variant) needs a
    /// composition that leaves out a kind, which `FabricHost` cannot build over the runtime (see the package report).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func unknownCommandKindWaitsInInboxWhileOtherLanesRun() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signIn("unknown", through: agent)
            try await agent.waitForOwning(account.key)
            let bob = try await scenario.peer("bob")
            let roomR = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let roomS = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let inbox = scenario.root.appending(path: "accounts/\(account.key.rawValue)/inbox.sqlite", directoryHint: .notDirectory)

            // Act
            try await agent.command(
                "submit",
                [
                    "account": .string(account.key.rawValue),
                    "raw": ["kind": "future.unknownKind", "payloadVersion": 1, "room": .string(roomR.rawValue), "payload": ["note": "from a newer build"]],
                ])
            try await agent.submitText("waits behind the unknown kind", to: roomR, account: account.key)
            try await agent.submitText("first in S", to: roomS, account: account.key)
            try await agent.submitText("second in S", to: roomS, account: account.key)
            try await eventually("both S sends reach the server", timeout: .seconds(60), interval: .milliseconds(200)) {
                try await scenario.serverMessages(in: roomS, as: bob.account).filter { event in
                    (try? event.decode(String.self, at: "sender")) == account.user.userID.rawValue
                        && (try? event.decode(String.self, at: "type")) == "m.room.message"
                }.count == 2
            }
            let inR = try await scenario.serverMessages(in: roomR, as: bob.account).filter { event in
                (try? event.decode(String.self, at: "sender")) == account.user.userID.rawValue
                    && (try? event.decode(String.self, at: "type")) == "m.room.message"
            }
            let rows = try DatabaseWriteLock.rowCount(of: "command", in: inbox)
            let queue = try await agent.probe("outgoing", account: account.key, room: roomR).member("items").elements()

            // Assert
            #expect(inR.isEmpty)
            #expect(rows == 2)
            #expect(queue.isEmpty)
        }
    }
}
