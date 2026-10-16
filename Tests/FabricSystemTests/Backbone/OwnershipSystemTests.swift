import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Ownership between two `FabricHost` processes on one root (backbone 3.2, 3.3; C11, C27, C100): a stopped owner keeps
/// its lease, a killed one loses it at once, and a replaced lock file never lets a stale owner write.
@Suite(.serialized, .scratchDirectory)
struct OwnershipSystemTests {
    /// BB-A2: the agent owns and is frozen with `SIGSTOP`, at a moment it holds no database write lock or `app.lock` probe
    /// the app's startup needs (`QuietStop`), for two minutes while an app host waits for the yield it asked
    /// for: the app never acquires and the store's commit counter does not move, also across a two-hour jump of the
    /// app's clocks (a backward jump is not representable: both clocks are monotonic, backbone 3.7). After `SIGCONT`
    /// the agent continues unfenced and yields as asked, so the app owns with the next generation; killing the app then
    /// lets the agent, standing by on `app.lock`, acquire with the generation after that (the one-second budget of that
    /// takeover is `HandoverBudgetTests.killedOwnerIsReplacedWithinOneSecond`).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(8)))
    func stoppedOwnerKeepsOwnershipWhileOtherProcessWaits() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signIn("stopped", through: agent)
            let first = try await agent.waitForOwning(account.key)
            try await agent.stopHoldingNoLock(QuietStop.locks(of: account, in: scenario))
            let app = try await scenario.launch(.app)
            try await app.waitForState("observing", of: account.key)
            let commitsBefore = try await app.probe("position", account: account.key).decode(Int64.self, at: "commitSeq")

            // Act
            try await Task.sleep(for: .seconds(60))
            try await app.command("advanceClock", ["milliseconds": 7_200_000])
            try await app.command("advanceClock", ["milliseconds": 7_200_000, "asleep": true])
            try await Task.sleep(for: .seconds(60))
            let appOwnedWhileStopped = app.ownership(of: account.key).contains { $0.state == "owning" }
            let commitsWhileStopped = try await app.probe("position", account: account.key).decode(Int64.self, at: "commitSeq")
            try await agent.controller.resume()
            let second = try await app.waitForOwning(account.key, timeout: .seconds(90))
            let agentYields = agent.ownership(of: account.key).filter { $0.state == "yielding" }.map(\.reason)
            try await app.kill()
            let third = try await agent.waitForOwning(account.key, after: first, timeout: .seconds(30))

            // Assert
            #expect(!appOwnedWhileStopped)
            #expect(commitsWhileStopped == commitsBefore)
            #expect(agentYields == ["requested"])
            #expect(second == first + 1)
            #expect(third == second + 1)
        }
    }

    /// BB-A3: while the agent owns (its silent cross-signing bootstrap over, so it has nothing left to commit), the
    /// test unlinks `owner.lock` and creates a new one; an app host then takes the new file's lock at once and its
    /// first transaction bumps the generation. The app starts with its runtime held, and a send written to the inbox
    /// through it while it holds `app.lock` and before that first transaction is work the agent has in hand at the
    /// takeover. A message nio sends next makes the agent's long poll return, and the agent's next write (the import
    /// of that command, the commit of that response or a step of other work in hand) is fenced: the agent yields as `fenced`, while the app keeps
    /// the account with the next generation and stores the message once.
    ///
    /// The agent's long poll is held at the proxy (`SyncGate`) from before the lock is replaced until the app owns and
    /// nio has sent, and the agent itself is frozen with `SIGSTOP` over the same span, at a moment it holds no
    /// database write lock and no probe of `app.lock` (`QuietStop`; the marker that closes the gate also leaves it
    /// intent steps and a reconciler pass in hand for a moment): every commit or request it makes then comes after the
    /// app's first transaction. An agent free to run would otherwise reach a commit or a request while the app holds
    /// `app.lock` and before its first transaction, at a moment the machine's load decides (the command in its inbox
    /// makes that likely), and yield as asked (backbone 3.3) without ever being fenced. The frozen span stays well
    /// inside the held long poll's first-byte deadline (the server timeout plus 15 s), whose expiry would make the
    /// agent repeat the request and yield as asked. The sync point of the refused write is the agent's lease ending
    /// (its `observing` transition after it owned), whose `yielding` state names `fenced`; the refused write itself is
    /// the agent's own record (`HostLog`, a weaker oracle: no event carries it), logged before the lease ends; the
    /// store's ownership row names the app.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func replacedLockFileStillFencesStaleOwner() async throws {
        try await SystemScenario.with(proxyClock: .virtual) { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signIn("fenced", through: agent)
            let stale = try await agent.waitForOwning(account.key)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            try await scenario.waitForCrossSigning(of: account, through: agent)
            let gate = try await SyncGate.close(scenario, account: account, through: agent) { try await bob.sendText("before the lock is replaced", to: room) }
            try await agent.stopHoldingNoLock(QuietStop.locks(of: account, in: scenario))
            let lock = scenario.root.appending(path: "accounts/\(account.key.rawValue)/owner.lock", directoryHint: .notDirectory)
            try FileManager.default.removeItem(at: lock)
            _ = FileManager.default.createFile(atPath: lock.path(percentEncoded: false), contents: Data())

            // Act
            let app = try await scenario.launch(.app, arguments: ["--runtime", "held"])
            try await app.submitText("in hand at the takeover", to: room, account: account.key)
            try await app.command("start")
            let fresh = try await app.waitForOwning(account.key)
            let sent = try await bob.sendText("after the lock was replaced", to: room)
            try await agent.controller.resume()
            try await gate.open()
            try await agent.waitForLeaseEnd(of: account.key, timeout: .seconds(90))
            let fenced = try await eventuallyFinds("the agent's fenced write is logged", timeout: .seconds(120), interval: .seconds(1)) {
                try HostLog.messages(of: agent.pid, containing: "writer fenced", window: .seconds(300)).first
            }
            try await eventually("the app stores the message", timeout: .seconds(60)) {
                try await app.timeline(of: room, account: account.key).contains { $0.event == sent.rawValue }
            }
            let stored = try await app.timeline(of: room, account: account.key).filter { $0.event == sent.rawValue }
            let row = try await app.probe("ownership", account: account.key)

            // Assert
            #expect(fresh == stale + 1)
            #expect(fenced.contains("generation \(stale), store holds \(fresh)"))
            #expect(stored.count == 1)
            #expect(try row.decode(Int64.self, at: "generation") == fresh)
            #expect(try row.decode(Int64.self, at: "holderPid") == Int64(app.pid))
            #expect(agent.ownership(of: account.key).last?.state == "observing")
            #expect(agent.yieldReason(of: account.key) == "fenced")
        }
    }
}
