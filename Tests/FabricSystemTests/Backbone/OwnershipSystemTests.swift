import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// Ownership between the roles on the in-process rig (backbone 3.3, 3.4; BB-A2, BB-A3; C11): a stopped owner keeps its
/// account however far the waiter's clocks move, and a lock file replaced under a running owner fences it at its next
/// commit. The members take `app.lock`, `agent.lock` and `owner.lock` through the production lock code on the root's
/// files, and a `flock` belongs to the open file, so they exclude each other as processes do; the quit and yield cycle
/// and the stand-ins' proofs run on both rigs (`OwnershipTwinSystemTests`). Every wait is an event of a member or an
/// answer of the server; time moves only through the rig's timeline.
@Suite(.scratchDirectory)
struct OwnershipSystemTests {
    /// BB-A2's stop clause and PN-S34's stopped holder on the in-process rig: the agent member owns and is paused (the
    /// rig's `SIGSTOP`); an app member launched on the root asks it to yield (the request is held for the paused agent)
    /// and waits for `owner.lock`. Through 2 minutes and then 2 hours of the rig's awake time, and 2 hours of machine
    /// sleep, each settled, the app never owns and the store is not written: its commit counter and its ownership row
    /// (the agent's generation and pid) stay as they were. The app's escalation probes the holder once per 10 s of its
    /// awake time, 12 times in the 2 minutes, 720 in the 2 hours and never in machine sleep, finds it stopped every time
    /// and never signals it. Once the agent is resumed it yields as asked, keeps running, and the app owns with exactly
    /// the next generation, which the store's ownership row then names with the app's pid, after a later commit. The
    /// pause and the probe stand for the real `SIGSTOP` and process table as
    /// `OwnershipTwinSystemTests.stoppedOwnerKeepsItsAccountAndIsNeverSignalledInProcessAsInProcesses` shows.
    @Test func stoppedOwnerKeepsOwnershipAcrossTwoAwakeHoursOnTheRig() async throws {
        try await HostRig.with(named: "stopped-owner") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let scenario = StoppedOwnerScenario(steps: [.awake(.seconds(120)), .awake(.seconds(7_200)), .asleep(.seconds(7_200))])

            // Act
            let outcome = try await scenario.run(on: InProcessTwin(rig: rig))

            // Assert
            #expect(outcome.beforeGenerationOffset == 0)
            #expect(outcome.holderBefore == .agent)
            #expect(outcome.unchangedWhileStopped == [true, true, true])
            #expect(outcome.probes == ProbeTally(perStep: [12, 720, 0], answers: ["unconfirmed"]))
            #expect(!outcome.ownedWhileStopped)
            #expect(outcome.nextOffset == 1)
            #expect(outcome.agentYields == ["requested"])
            #expect(outcome.agentEnd == nil)
            #expect(outcome.afterGenerationIsNext)
            #expect(outcome.holderAfter == .app)
            #expect(outcome.commitAdvanced)
        }
    }

    /// BB-A3 on the in-process rig: the agent member owns the account, its long poll parked at the server, and does not
    /// yield when asked (`--ignore-yields`). The account's `owner.lock` is unlinked and created anew under it; an app
    /// member launched on the root takes the new file's lock at once (a `flock` belongs to the open file, so the agent's
    /// lock on the unlinked file stops no one) and commits the next generation. The agent's next commit is fenced: its
    /// lease ends as `fenced`. That commit is of the first news the server has for the agent once the app took the
    /// account: a message bob then sends, which answers both members' parked long polls. Once the rig settled after
    /// bob's message, the app stores the message once, and the store's ownership row names the app's generation and
    /// pid.
    @Test func replacedLockFileFencesTheStaleOwnerOnTheRig() async throws {
        try await HostRig.with(named: "fence-replaced-lock") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let twin = InProcessTwin(rig: rig)
            let bob = try rig.model.registerUser("bob")
            let alice = try rig.model.registerUser("alice")
            let room = try await twin.room(createdBy: bob, joining: [alice])
            let agent = try await rig.launch(.agent, ["--ignore-yields", "true"])
            let account = try await rig.signIn(alice, through: agent)
            let stale = try await agent.waitForOwning(account.key)
            try await rig.time.settle()
            let lock = rig.root.appending(path: "accounts/\(account.key.rawValue)/owner.lock", directoryHint: .notDirectory)
            try FileManager.default.removeItem(at: lock)
            try Data().write(to: lock)

            // Act
            let app = try await rig.launch(.app)
            let fresh = try await app.waitForOwning(account.key)
            try await rig.time.settle()
            let message = try await twin.deliver("after the lock was replaced", to: room, as: bob, owner: app)
            let stored = try await app.eventStates([message], account: account.key)
            let row = try await StoreHolding.read(account.key, through: app)

            // Assert
            #expect(fresh == stale + 1)
            #expect(agent.yieldReasons(of: account.key) == ["fenced"])
            #expect(agent.ownership(of: account.key).last?.state == "observing")
            #expect(stored.map(\.placements) == [1])
            #expect(row.generation == fresh)
            #expect(row.holderPid == Int64(app.identity.pid))
        }
    }

}

/// The account store's commit counter and ownership row, as a host's store probes read them.
struct StoreHolding: Sendable, Equatable {
    /// `store_meta`'s commit counter.
    let commitSeq: Int64
    /// The generation of the last acquisition.
    let generation: Int64
    /// The pid of the process that made it.
    let holderPid: Int64

    /// Reads them through `host`'s probes of `account`.
    static func read(_ account: AccountKey, through host: some HostEndpoint) async throws -> StoreHolding {
        let position = try await host.probe("position", account: account)
        let ownership = try await host.probe("ownership", account: account)
        return StoreHolding(
            commitSeq: try position.decode(Int64.self, at: "commitSeq"), generation: try ownership.decode(Int64.self, at: "generation"),
            holderPid: try ownership.decode(Int64.self, at: "holderPid"))
    }
}

extension HostEndpoint {
    /// The reason of every `yielding` event of `account` so far, oldest first.
    func yieldReasons(of account: AccountKey) -> [String] {
        ownership(of: account).filter { $0.state == "yielding" }.compactMap(\.reason)
    }
}
