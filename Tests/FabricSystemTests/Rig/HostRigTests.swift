import FabricAccount
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricRuntime
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricTestServer
import FabricTestTime
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `HostRig`'s own checks (docs/TESTING.md 2 "Processes"; BB CR-W13-97): its members exclude each other on their role
/// locks as processes do, hand an account over with the next generation, release every lock at the instant they are
/// abandoned and send every request to the in-process homeserver; its probe answers as the process table would; on their
/// manual clocks a backoff is the policy's exact delay.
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
    /// the agent's lease of that generation ends, and the app owns the account with exactly the next generation. The
    /// app is launched once the agent settled: a manual-clock app tries `app.lock` once, and an agent's `LOCK_SH` probe
    /// of it under way would refuse it.
    @Test func appMemberTakesTheAgentsAccountWithTheNextGeneration() async throws {
        try await HostRig.with(named: "rig-yield") { rig in
            // Arrange
            let agent = try await rig.launch(.agent)
            let account = try await rig.signIn("alice", through: agent)
            let first = try await agent.waitForOwning(account.key)
            try await agent.settle()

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
            try await app.settle()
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

    /// A member parked at a point in its own crash world (`lease.afterBump`, its acquisition's bump committed) that dies
    /// there never owns: its death lets the pause go and the point fails in the dead world, so the acquisition is refused
    /// with the point's injected failure and the dead member, left to run in its dead world until it settles, only ever
    /// says it observes, blocked by that refusal (its dropped lines; had the point proceeded, it would have held the
    /// lease and been blocked later, building its owner). The point fired once, in that member's world only, and once
    /// its run is brought to its end the next member owns the account with the generation after the dead one's bump. The
    /// member is severed only once its `acquiring` line is written: the host's reporter writes ownership lines from its
    /// own task, apart from the acquisition that reaches the point, so nothing else orders that line before the severance.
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
            try await parked.waitForState("acquiring", of: account.key)
            let injected = ConstraintName(kind: .storeInvariant, detail: "injected failure at lease.afterBump")
            let refused = ObservingReason.blocked(.acquisition(.store(.constraint(injected))))

            // Act
            parked.sever()
            try await parked.settle()
            let attempted = parked.lines.droppedEvents(named: "ownership").compactMap { OwnershipEvent($0) }
            try await parked.bringToEnd(.leave)
            let app = try await rig.launch(.app)
            let next = try await app.waitForOwning(account.key, after: owned)

            // Assert
            #expect(boundary.text == "lease.afterBump#1")
            #expect(parked.ownership(of: account.key).allSatisfy { $0.state != "owning" })
            #expect(attempted.map(\.account) == [account.key])
            #expect(attempted.map(\.state) == ["observing"])
            #expect(attempted.map(\.reason) == [String(describing: refused)])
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
            try await app.settle()
            let counts = rig.wire.counts
            let logged = rig.server.exchanges.count

            // Assert
            #expect(counts.routed > 0)
            #expect(counts.routed == logged)
            #expect(counts.unrouted == 0)
        }
    }

    /// A member backs a failed sync off by exactly the backoff policy's first delay, never a random share of it
    /// (backbone 4.6; CR-W13-144): an agent whose apply of the response to its parked long poll fails after parsing (an
    /// armed `sync.afterParse` `fail`, the halt a catch-up test injects) sends no `/sync` while the rig moves 1 ms short
    /// of 2 s, and exactly one, from the failed request's `since`, as it moves the last millisecond. With a random factor
    /// in (0, 1] the retry would go out at a random point of the 2 s, and a test stepping 50 ms past a halt would see the
    /// response applied twice one time in forty.
    @Test func memberRetriesAFailedSyncAfterExactlyThePolicysFirstDelay() async throws {
        try await HostRig.with(named: "rig-sync-backoff") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let agent = try await rig.launch(.agent)
            let account = try await rig.signIn("alice", through: agent)
            _ = try await agent.waitForOwning(account.key)
            let bob = try InProcessPeer(connection: rig.server, account: try rig.model.registerUser("bob"))
            try await rig.time.settle()
            let parked = rig.server.exchanges(matching: .sync)
            let parses = agent.scope.occurrences(of: "sync.afterParse")
            agent.scope.arm(CrashScopeRule(name: "sync.afterParse", match: .every, action: .fail))
            _ = try await bob.createRoom(inviting: [account.user.userId], encrypted: false)
            try await rig.time.settle()
            let failedApplies = agent.scope.occurrences(of: "sync.afterParse") - parses

            // Act
            try await rig.time.advance(by: .seconds(2) - .milliseconds(1))
            let shortOfTheDelay = rig.server.exchanges(matching: .sync).dropFirst(parked.count)
            try await rig.time.advance(by: .milliseconds(1))
            let atTheDelay = rig.server.exchanges(matching: .sync).dropFirst(parked.count)

            // Assert
            #expect(failedApplies == 1)
            #expect(shortOfTheDelay.isEmpty)
            #expect(atTheDelay.map { $0.request.queryValue("since") } == [parked.last?.request.queryValue("since")])
        }
    }

    /// The app member's probe answers as the process table would: an agent member that runs is `headlessRole`, a
    /// paused one `unconfirmed` (never signalled, as a stopped process), an app member `uiRole`, an unknown pid
    /// `notRunning`; the probe's `SIGTERM` to the resumed agent runs its stop path, and once its run returned the probe
    /// finds it gone.
    @Test func appProbeFindsAPausedAgentStoppedAndItsSigtermEndsTheAgent() async throws {
        try await HostRig.with(named: "rig-probe") { rig in
            // Arrange
            let agent = try await rig.launch(.agent)
            try await agent.settle()
            let app = try await rig.launch(.app)
            try await agent.settle()
            let probe = RigHolderProbe(directory: rig.directory, output: HostOutput(sink: MemberLines(name: "probe")))

            // Act
            let running = await probe.identify(pid: agent.identity.pid)
            try agent.pause()
            let paused = await probe.identify(pid: agent.identity.pid)
            try await agent.resume()
            let interface = await probe.identify(pid: app.identity.pid)
            let unknown = await probe.identify(pid: RigDirectory.firstPid - 1)
            await probe.terminate(pid: agent.identity.pid)
            let end = await agent.runEnd()
            let gone = await probe.identify(pid: agent.identity.pid)

            // Assert
            #expect(running == .headlessRole)
            #expect(paused == .unconfirmed)
            #expect(interface == .uiRole)
            #expect(unknown == .notRunning)
            #expect(end == .quit)
            #expect(agent.events(named: "exited").count == 1)
            #expect(gone == .notRunning)
            #expect(rig.directory.terminations == [agent.identity.pid])
        }
    }

    /// A member whose keychain read is held for the user (`awaitingUser`, a lane parked on its own thread) is not
    /// settled, though no task of it is busy: a settle in a cancelled task reports the cancellation instead of
    /// returning. Once the read is answered, the member settles with no external wait but outside ones.
    @Test func memberWithAKeychainReadUnderWaySettlesOnlyOnceTheLaneEnds() async throws {
        try await HostRig.with(named: "rig-settle-lane") { rig in
            // Arrange
            let first = try await rig.launch(.app)
            let account = try await rig.signIn("erin", through: first)
            _ = try await first.waitForOwning(account.key)
            try await first.quit()
            let app = try await rig.launch(.app, ["--runtime", "held"])
            try await app.command("keychain", ["state": "awaitingUser"])
            try await app.command("start")
            _ = try await app.next(event: "keychain") { _ in true }
            await app.time.activity.quiescent()
            let pending = app.time.activity.snapshot?.external ?? []

            // Act
            let attempt = Task { try await app.settle() }
            attempt.cancel()
            let held = await attempt.result
            try await app.command("keychain", ["state": "unlocked"])
            try await app.settle()
            let settled = app.time.activity.snapshot

            // Assert
            #expect(pending.contains("keychain.lane"))
            #expect(throws: HarnessFailure.cancelled(what: "\(app.name) to settle")) { try held.get() }
            #expect(settled?.busy == 0)
            #expect(settled?.external.allSatisfy(HostQuiescence.outsideWaits.contains) == true)
        }
    }

    /// A keychain read held for the user is the dialog of a process; when the member is abandoned it goes with it: the
    /// read answers, its lane ends, and the dead member's run is brought as far as its outside waits with none of its
    /// own left.
    @Test func memberAbandonedWhileAKeychainReadWaitsForTheUserEndsThatRead() async throws {
        try await HostRig.with(named: "rig-dead-dialog") { rig in
            // Arrange
            let first = try await rig.launch(.app)
            let account = try await rig.signIn("frank", through: first)
            _ = try await first.waitForOwning(account.key)
            try await first.quit()
            let app = try await rig.launch(.app, ["--runtime", "held"])
            try await app.command("keychain", ["state": "awaitingUser"])
            try await app.command("start")
            _ = try await app.next(event: "keychain") { _ in true }

            // Act
            try await app.abandon()
            let left = app.time.activity.snapshot

            // Assert
            #expect(left?.busy == 0)
            #expect(left?.external.contains("keychain.lane") == false)
            #expect(left?.external.allSatisfy(HostQuiescence.outsideWaits.contains) == true)
            #expect(app.ending == .abandoned)
        }
    }

    /// The shared keychain and notification-center files outlive a member as they outlive a process, so they take a
    /// live member's calls and refuse an abandoned one's: what the member writes before its death another member reads,
    /// and what it writes after never lands.
    @Test func abandonedMembersKeychainAndNotificationCenterCallsAreRefused() async throws {
        try await HostRig.with(named: "rig-dead-writes") { rig in
            // Arrange
            let app = try await rig.launch(.app)
            let agent = try await rig.launch(.agent)
            let alive = KeychainItemName(service: "app.fabric.test.rig", account: try AccountKey("00112233445566778899aabbccddeeff"))
            let dead = KeychainItemName(service: "app.fabric.test.rig", account: try AccountKey("ffeeddccbbaa99887766554433221100"))
            let aliveNotice = try NotificationIdentifier("fab1.rig.alive")
            let deadNotice = try NotificationIdentifier("fab1.rig.dead")
            let liveWrite = app.member.environment.keychain.add(alive, value: SecretBytes([1]))
            try app.member.environment.center.append(.remove([aliveNotice], presenter: app.name))

            // Act
            app.sever()
            let deadWrite = app.member.environment.keychain.add(dead, value: SecretBytes([2]))
            let deadAppend = Result { () throws(CenterJournalError) in try app.member.environment.center.append(.remove([deadNotice], presenter: app.name)) }
            try await app.bringToEnd(.leave)
            let readAlive = agent.member.environment.keychain.read(alive)
            let readDead = agent.member.environment.keychain.read(dead)
            let removals = try agent.member.environment.center.state().removals

            // Assert
            #expect(liveWrite == .success)
            #expect(deadWrite == .notAvailable)
            #expect(throws: CenterJournalError.writerDead) { try deadAppend.get() }
            #expect(Self.status(of: readAlive) == .success)
            #expect(Self.status(of: readDead) == .itemNotFound)
            #expect(removals == [aliveNotice])
        }
    }

    /// The status of a keychain read: `success` when it found the item.
    private static func status(of read: KeychainRead) -> KeychainStatus {
        switch read {
        case .found: .success
        case .failed(let status): status
        }
    }
}
