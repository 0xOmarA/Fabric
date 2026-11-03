import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestServer
import FabricTestTime
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `HostRig`'s own checks (docs/TESTING.md 2 "Processes"; BB CR-W13-97): its members exclude each other on their role
/// locks as processes do, hand an account over with the next generation, release every lock at the instant they are
/// abandoned and send every request to the in-process homeserver; its probe answers as the process table would.
@Suite(.scratchDirectory)
struct HostRigTests {
    /// While one member of a role runs, a second member of that role on the same root is refused its role lock
    /// (`app.lock` for the app, `agent.lock` for the agent), as a second process of the role is; once the first quit,
    /// the next member of the role starts.
    @Test(arguments: [HostRole.app, HostRole.agent])
    func secondMemberOfARoleIsRefusedItsRoleLockUntilTheFirstQuits(role: HostRole) async throws {
        try await HostRig.with(named: "rig-exclusion-\(role.name)") { rig in
            // Arrange
            let first = try await rig.launch(role)

            // Act
            let refusal = await #expect(throws: RigFailure.self) {
                _ = try await rig.launch(role)
            }
            let firstEnd = try await first.quit()
            let third = try await rig.launch(role)
            let thirdEnd = try await third.quit()

            // Assert
            #expect(refusal == RigFailure.launchFailed(role: role.name, reason: "roleLockHeld"))
            #expect(firstEnd == .quit)
            #expect(third.events(named: "ready").count == 1)
            #expect(thirdEnd == .quit)
        }
    }

    /// An agent member owns an account; an app member launched on the root asks it to yield over the rig's signal bus,
    /// the agent's lease of that generation ends, and the app owns the account with exactly the next generation.
    @Test func appMemberTakesTheAgentsAccountWithTheNextGeneration() async throws {
        try await HostRig.with(named: "rig-yield") { rig in
            // Arrange
            let agent = try await rig.launch(.agent)
            let account = try await rig.signIn("alice", through: agent)
            let first = try await agent.waitForOwning(account.key)

            // Act
            let app = try await rig.launch(.app)
            let next = try await app.waitForOwning(account.key, after: first)
            let ended = try await agent.waitForLeaseEnd(account.key, generation: first)

            // Assert
            #expect(next == first + 1)
            #expect(ended.account == account.key)
            #expect(agent.ownership(of: account.key).compactMap(\.generation) == [first])
        }
    }

    /// The instant a member that owns an account is abandoned, every lock file it held is released (its `app.lock` and
    /// the account's `owner.lock` are free to anyone), before its run has ended; its run then ends with no task left,
    /// and the next app member owns the account with the next generation.
    @Test func abandonedMemberReleasesItsLocksAtOnceAndLeavesNoTask() async throws {
        try await HostRig.with(named: "rig-abandon") { rig in
            // Arrange
            let app = try await rig.launch(.app)
            let account = try await rig.signIn("bob", through: app)
            let first = try await app.waitForOwning(account.key)
            await app.settle()
            let paths = FabricPaths(root: rig.root, cachesRoot: rig.root.appending(path: "caches", directoryHint: .isDirectory))
            let store = StoreLocation(root: paths, account: account.key)
            let heldBefore = app.files.heldLocks

            // Act
            app.sever()
            let heldAfter = app.files.heldLocks
            let ownerLock = RoleLock.probeOwnerLock(of: store)
            let appLock = RoleLock.isAppRunning(paths)
            try await app.bringToEnd(.leave)
            let successor = try await rig.launch(.app)
            let next = try await successor.waitForOwning(account.key, after: first)

            // Assert
            #expect(heldBefore == 2)
            #expect(heldAfter == 0)
            #expect(ownerLock == .free)
            #expect(appLock == .notRunning)
            #expect(app.time.activity.snapshot?.live == 0)
            #expect(app.ending == .abandoned)
            #expect(next == first + 1)
        }
    }

    /// A member parked at a point in its own crash world (`lease.afterBump`, its acquisition's bump committed) and then
    /// abandoned never owns: the abandon lets the pause go and the point fails in the dead world. The point fired once,
    /// in that member's world only, and the next member owns the account with the generation after the dead one's bump.
    @Test func memberAbandonedWhileParkedAtAPointNeverOwnsAndTheNextOneDoes() async throws {
        try await HostRig.with(named: "rig-paused-abandon") { rig in
            // Arrange
            let first = try await rig.launch(.agent)
            let account = try await rig.signIn("dave", through: first)
            let owned = try await first.waitForOwning(account.key)
            try await first.quit()
            let parked = try await rig.launch(.agent, ["--runtime", "held"])
            let pause = CrashPause()
            parked.scope.arm(CrashScopeRule(name: "lease.afterBump", match: .every, action: .pause(pause)))
            try await parked.command("start")
            let boundary = await pause.arrival()

            // Act
            try await parked.abandon()
            let app = try await rig.launch(.app)
            let next = try await app.waitForOwning(account.key, after: owned)

            // Assert
            #expect(boundary.text == "lease.afterBump#1")
            #expect(parked.ownership(of: account.key).allSatisfy { $0.state != "owning" })
            #expect(parked.scope.occurrences(of: "lease.afterBump") == 1)
            #expect(app.scope.occurrences(of: "lease.afterBump") == 1)
            #expect(next == owned + 2)
        }
    }

    /// Every request a rig's members make goes through the rig's wire to its in-process homeserver: a member that signs
    /// an account in and owns it sent requests, every one of them reached the server's log, and none named another host.
    @Test func membersSendEveryRequestToTheInProcessHomeserver() async throws {
        try await HostRig.with(named: "rig-wire") { rig in
            // Arrange
            let app = try await rig.launch(.app)

            // Act
            let account = try await rig.signIn("carol", through: app)
            _ = try await app.waitForOwning(account.key)
            await app.settle()
            let counts = rig.wire.counts
            let logged = rig.server.exchanges.count

            // Assert
            #expect(counts.routed > 0)
            #expect(counts.routed == logged)
            #expect(counts.unrouted == 0)
        }
    }

    /// The app member's probe answers as the process table would: an agent member that runs is `headlessRole`, a
    /// paused one `unconfirmed` (never signalled, as a stopped process), an app member `uiRole`, an unknown pid
    /// `notRunning`; the probe's `SIGTERM` to the resumed agent runs its stop path and its run ends.
    @Test func appProbeFindsAPausedAgentStoppedAndItsSigtermEndsTheAgent() async throws {
        try await HostRig.with(named: "rig-probe") { rig in
            // Arrange
            let agent = try await rig.launch(.agent)
            let app = try await rig.launch(.app)
            await agent.settle()
            let probe = RigHolderProbe(directory: rig.directory, output: HostOutput(sink: MemberLines(name: "probe")))

            // Act
            let running = await probe.identify(pid: agent.identity.pid)
            try agent.pause()
            let paused = await probe.identify(pid: agent.identity.pid)
            try agent.resume()
            let interface = await probe.identify(pid: app.identity.pid)
            let unknown = await probe.identify(pid: RigDirectory.firstPid - 1)
            await probe.terminate(pid: agent.identity.pid)
            _ = try await agent.next(event: "exited") { _ in true }
            let gone = await probe.identify(pid: agent.identity.pid)

            // Assert
            #expect(running == .headlessRole)
            #expect(paused == .unconfirmed)
            #expect(interface == .uiRole)
            #expect(unknown == .notRunning)
            #expect(gone == .notRunning)
            #expect(rig.directory.terminations == [agent.identity.pid])
        }
    }
}
