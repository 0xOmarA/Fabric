import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Ownership across real `FabricHost` processes on manual clocks (backbone 3.3, 3.4; BB-A2, BB-A3; C11): what only the
/// kernel's `flock` semantics between processes show. A stopped owner keeps its account however far the waiter's
/// clocks move, a lock file replaced under a running owner fences it at its next commit, and a cycle of quits and
/// yields moves the account between the roles with exactly the next generation each time. Every wait is an event of a
/// host or an answer of the server; time moves only through the rig's timeline.
@Suite(.scratchDirectory)
struct OwnershipSystemTests {
    /// BB-A2's stop clause: the agent owns and is stopped with `SIGSTOP`; an app launched on the root asks it to yield
    /// (the signal waits for the stopped agent) and waits for `owner.lock`. Through 2 minutes and then 2 hours of the
    /// rig's awake time, and 2 hours of machine sleep, each settled, the app never owns and the store is not written:
    /// its commit counter and its ownership row (the agent's generation and pid) stay as they were. Once the agent is
    /// resumed it yields as asked, keeps running, and the app owns with exactly the next generation, which the store's
    /// ownership row then names.
    @Test func stoppedOwnerKeepsOwnershipAcrossTwoManualHours() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let agent = try await rig.launch(.agent)
            let account = try await rig.signIn("alice", through: agent)
            let first = try await agent.waitForOwning(account.key)
            try await rig.settle()
            try await rig.stop(agent, holdingNone: QuietStop.locks(of: account.key, root: rig.root))
            let app = try await rig.launch(.app)
            try await rig.settle()
            let before = try await StoreHolding.read(account.key, through: app)

            // Act
            try await rig.advance(by: .seconds(120))
            let afterMinutes = try await StoreHolding.read(account.key, through: app)
            try await rig.advance(by: .seconds(7_200))
            let afterAwakeHours = try await StoreHolding.read(account.key, through: app)
            try await rig.sleepMachine(for: .seconds(7_200))
            try await rig.settle()
            let afterSleptHours = try await StoreHolding.read(account.key, through: app)
            let ownedWhileStopped = app.ownership(of: account.key).contains { $0.state == "owning" }
            try await rig.resume(agent)
            try await rig.settle()
            let next = try await app.waitForOwning(account.key, after: first)
            try await agent.waitForLeaseEnd(account.key, generation: first)
            let after = try await StoreHolding.read(account.key, through: app)

            // Assert
            #expect(before.generation == first)
            #expect(before.holderPid == Int64(agent.pid))
            #expect([afterMinutes, afterAwakeHours, afterSleptHours] == [before, before, before])
            #expect(!ownedWhileStopped)
            #expect(next == first + 1)
            #expect(agent.yieldReasons(of: account.key) == ["requested"])
            #expect(!agent.system.hasExited)
            #expect(after.generation == next)
            #expect(after.holderPid == Int64(app.pid))
            #expect(after.commitSeq > before.commitSeq)
        }
    }

    /// BB-A3: the agent owns the account, its long poll parked at its listener, and does not yield when asked
    /// (`--ignore-yields`, so it neither handles the app's signal nor yields at its own boundaries). The account's
    /// `owner.lock` is unlinked and created anew under it; an app launched on the root takes the new file's lock at
    /// once and commits the next generation. The agent's next commit is fenced: its lease ends as `fenced`. That commit
    /// is of the first news tuwunel has for the agent once the app took the account: the presence the app's first
    /// `/sync` sets, which the settle after the launch hands to the agent's parked poll (CR-W13-165), or at the latest a
    /// message bob then sends, which the next settle hands to every parked poll. Once the rig settled after bob's
    /// message, the app stores the message once, and the store's ownership row names the app's generation and pid.
    @Test func replacedLockFileFencesTheStaleOwnerOnManualTime() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let bob = try await rig.tenant.registerUser(prefix: "bob")
            let alice = try await rig.tenant.registerUser(prefix: "alice")
            let room = try await rig.room(createdBy: bob, joining: [alice])
            let agent = try await rig.launch(.agent, arguments: ["--ignore-yields", "true"])
            let account = try await rig.signIn(alice, through: agent)
            let stale = try await agent.waitForOwning(account.key)
            try await rig.settle()
            let lock = rig.root.appending(path: "accounts/\(account.key.rawValue)/owner.lock", directoryHint: .notDirectory)
            try FileManager.default.removeItem(at: lock)
            try Data().write(to: lock)

            // Act
            let app = try await rig.launch(.app)
            try await rig.settle()
            let fresh = try await app.waitForOwning(account.key)
            let message = try await rig.post("after the lock was replaced", to: room, as: bob, transaction: "fence-1")
            try await rig.settle()
            let stored = try await app.eventStates([message], account: account.key)
            let row = try await StoreHolding.read(account.key, through: app)

            // Assert
            #expect(fresh == stale + 1)
            #expect(agent.yieldReasons(of: account.key) == ["fenced"])
            #expect(agent.ownership(of: account.key).last?.state == "observing")
            #expect(stored.map(\.placements) == [1])
            #expect(row.generation == fresh)
            #expect(row.holderPid == Int64(app.pid))
        }
    }

    /// The handover cycle, once, with quit and yield steps only (no kill): the agent owns; an app launches and the agent
    /// yields to it; the app quits and the agent, standing by on `app.lock`, owns again; a second app does the same.
    /// Each step is awaited by its `owning` event and settled, and bob posts a message after each. The generations run
    /// up by exactly one per step, every yield of the agent is the one asked for, and the agent's store holds every
    /// message exactly once at the end.
    @Test func quitAndYieldCycleMovesTheAccountWithTheNextGenerationEachStep() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let bob = try await rig.tenant.registerUser(prefix: "bob")
            let alice = try await rig.tenant.registerUser(prefix: "alice")
            let room = try await rig.room(createdBy: bob, joining: [alice])
            let agent = try await rig.launch(.agent)
            let account = try await rig.signIn(alice, through: agent)
            var generations = [try await agent.waitForOwning(account.key)]
            try await rig.settle()
            var posted = [try await rig.deliver("cycle 0", to: room, as: bob, owner: agent)]

            // Act
            for round in 1...2 {
                let app = try await rig.launch(.app)
                try await rig.settle()
                generations.append(try await app.waitForOwning(account.key, after: generations.last))
                try await rig.settle()
                posted.append(try await rig.deliver("cycle \(2 * round - 1)", to: room, as: bob, owner: app))
                try await app.quit()
                generations.append(try await agent.waitForOwning(account.key, after: generations.last))
                try await rig.settle()
                posted.append(try await rig.deliver("cycle \(2 * round)", to: room, as: bob, owner: agent))
            }
            let stored = try await agent.eventStates(posted, account: account.key)
            let first = try #require(generations.first)

            // Assert
            #expect(generations == Array(first...(first + 4)))
            #expect(agent.ownership(of: account.key).compactMap(\.generation) == [first, first + 2, first + 4])
            #expect(agent.yieldReasons(of: account.key) == ["requested", "requested"])
            #expect(stored.map(\.event) == posted.map(\.rawValue))
            #expect(stored.map(\.placements) == [1, 1, 1, 1, 1])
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

extension ProcessRig {
    /// Posts `body` to `room` as `sender` (its transaction ID made from the body) and returns once `owner`, the account's
    /// owner, consumed the answer of its parked long poll that carries it and the rig settled.
    fileprivate func deliver(_ body: String, to room: RoomId, as sender: TestAccount, owner: ProcessRigHost) async throws -> EventId {
        let poll = try await owner.parkedPoll()
        let event = try await post(body, to: room, as: sender, transaction: body.replacingOccurrences(of: " ", with: "-"))
        try await owner.waitForAnswer(to: poll)
        try await settle()
        return event
    }
}

extension HostEndpoint {
    /// The reason of every `yielding` event of `account` so far, oldest first.
    func yieldReasons(of account: AccountKey) -> [String] {
        ownership(of: account).filter { $0.state == "yielding" }.compactMap(\.reason)
    }
}
