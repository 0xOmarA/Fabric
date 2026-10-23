import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// The control lines and options of `FabricHost` that stand for the user's actions and the platform's failures the
/// notification and identity suites drive (PN 4.4): each line does what its row says, observed in the account store
/// (read by `sqlite3`), at the proxy, in the shared notification center or in the host's events, never through the
/// line's own answer alone.
@Suite(.serialized, .scratchDirectory)
struct HostControlLineSystemTests {
    /// `provision` with the login answer's refresh token, lifetime and `Date`: the credentials row keeps the refresh
    /// token and schedules the proactive refresh at half the lifetime from the issue instant (EI 1.10).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func provisionWithRefreshTokenSchedulesTheRefreshAtHalfLife() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let user = try await scenario.registerUser("refreshline")
            let issued = "Wed, 07 Oct 2026 10:00:00 GMT"
            let issuedMilliseconds: Int64 = 1_791_367_200_000

            // Act
            let result = try await app.command(
                "provision",
                [
                    "user": .string(user.userID.rawValue), "device": .string(user.deviceID.rawValue), "accessToken": .string(user.accessToken),
                    "refreshToken": "refresh-line-token", "expiresInMilliseconds": 3_600_000, "issuedAt": .string(issued),
                    "homeserver": .string(scenario.homeserver.absoluteString),
                ])
            let account = SystemAccount(user: user, key: try result.decode(AccountKey.self, at: "account"))
            let row = try StoreRows(account, in: scenario).values(
                "SELECT (refresh_token IS NOT NULL) || '|' || refresh_due_at || '|' || expires_at FROM credentials")

            // Assert
            #expect(row == ["1|\(issuedMilliseconds + 1_800_000)|\(issuedMilliseconds + 3_600_000)"])
        }
    }

    /// `logout`: the account enters the journal and every host's journal wipes it: its directory goes and the registry
    /// lists it no more. The journal deletes the directory in `wipingLocal` and removes the registry row only after its
    /// `serverLogout` step, so the test waits for each of the two ends on its own instead of reading the registry once
    /// the directory is gone.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func logoutLineRunsTheJournalToTheWipe() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("logoutline", through: app)
            let directory = scenario.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)

            // Act
            let answer = try await app.command("logout", ["account": .string(account.key.rawValue)])
            try await eventually("the account's directory is wiped", timeout: .seconds(90), interval: .milliseconds(100)) {
                !FileManager.default.fileExists(atPath: directory.path(percentEncoded: false))
            }
            try await eventually("the registry lists the account no more", timeout: .seconds(90), interval: .milliseconds(100)) {
                try await app.stage(of: account.key) == nil
            }
            let listed = try await app.command("status").member("accounts").elements().compactMap { try? $0.decode(AccountKey.self, at: "account") }

            // Assert
            #expect(try answer.decode(String.self, at: "stage").hasPrefix("loggingOut"))
            #expect(!listed.contains(account.key))
        }
    }

    /// `notificationSettings` `deviceDelivery`: off and on again write the account's local preference row (PN 1.12) and
    /// never a push rule.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func deviceDeliveryLineWritesOnlyTheLocalPreference() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("deviceline", through: app)
            let store = StoreRows(account, in: scenario)
            let mark = try await scenario.logMark()

            // Act
            try await app.command("notificationSettings", ["account": .string(account.key.rawValue), "deviceDelivery": "off"])
            let off = try store.values("SELECT device_delivery FROM notify_prefs")
            try await app.command("notificationSettings", ["account": .string(account.key.rawValue), "deviceDelivery": "on"])
            let on = try store.values("SELECT device_delivery FROM notify_prefs")
            let ruleWrites = try await scenario.proxy.log(since: mark).filter { $0.path.contains("/pushrules") && $0.method != "GET" }

            // Assert
            #expect(off == ["2"])
            #expect(on == ["1"])
            #expect(ruleWrites.isEmpty)
        }
    }

    /// `notificationSettings` `backgroundDelivery` off (PN 1.2.4): an agent host started while it is off is dormant and
    /// owns nothing, and once the app switches it on again and quits, that agent owns.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func agentStartedWhileBackgroundDeliveryIsOffStaysDormantUntilItIsOn() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("dormantline", through: app)
            try await app.command("notificationSettings", ["backgroundDelivery": "off"])
            try await app.quit()

            // Act
            let agent = try await scenario.launch(.agent)
            _ = try await agent.channel.waitForEvent(named: "dormant", timeout: .seconds(30))
            let again = try await scenario.launch(.app)
            try await again.waitForOwning(account.key)
            let ownedWhileOff = agent.ownership(of: account.key).contains { $0.state == "owning" }
            try await again.command("notificationSettings", ["backgroundDelivery": "on"])
            try await again.quit()
            try await agent.waitForOwning(account.key)

            // Assert
            #expect(!ownedWhileOff)
            #expect(!agent.hasExited)
        }
    }

    /// `notificationSettings` `backgroundDelivery` off while an agent host runs: the agent reports `dormant` and exits,
    /// as the agent whose job the app unregisters ends (F-PN4).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func backgroundDeliveryOffEndsARunningAgentHost() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("endline", through: agent)
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(account.key)

            // Act
            try await app.command("notificationSettings", ["backgroundDelivery": "off"])
            let exit = await agent.controller.process.waitForExit(timeout: .seconds(30))

            // Assert
            #expect(exit == .exited(EXIT_SUCCESS))
            #expect(agent.channel.events(named: "dormant").count == 1)
        }
    }

    /// `--ignore-yields true`: the agent owner never yields on the app's request, so the app's escalation ends it after
    /// ten seconds of the app's awake time (PN 1.3.3) and the app owns; the agent never yielded as requested (no
    /// `yielding(requested)` state among its ownership events). An owner
    /// that ignores yields ignores their stand-in at its commit boundaries too (`BoundaryYield.never`), so the agent
    /// commits once while the app waits for it (it imports a command submitted through it): an agent that yielded at
    /// that commit would end its ownership before the escalation. Its network is gone first (`quietOwner`), so nothing
    /// it sends can answer.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func ignoredYieldRequestsEndOnlyAtTheEscalation() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent, arguments: ["--ignore-yields", "true"])
            let account = try await scenario.signedIn("ignoreline", through: agent)
            let quiet = try await StoppedOwner.quietOwner(agent, account: account, scenario: scenario)

            // Act
            let app = try await scenario.launch(.app)
            try await app.waitForState("observing", of: account.key)
            try await agent.command("submit", ["account": .string(account.key.rawValue), "createRoom": ["name": "ignoreline"]])
            try await eventually("the agent imports the command while the app waits", timeout: .seconds(60), interval: .milliseconds(50)) {
                try await agent.liveIntentKinds(of: account.key).contains("sync.createRoom")
            }
            try await app.advanceAwake(by: .seconds(12), step: .seconds(2))
            try await app.waitForOwning(account.key)
            let exit = await agent.controller.process.waitForExit(timeout: .seconds(30))
            let requestedYields = agent.ownership(of: account.key).filter { $0.state == "yielding" && $0.reason == "requested" }
            try await quiet.end(waking: [app])

            // Assert
            #expect(exit != nil)
            #expect(requestedYields.isEmpty)
        }
    }

    /// `presenterFailure`: while adds fail as `unavailable` a message is decided but nothing reaches the shared center
    /// (the host reports `addFailed`); once cleared with `none`, the retried pass posts it.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func presenterFailureFailsEveryAddUntilCleared() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("presenterline", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)

            // Act
            try await agent.command("presenterFailure", ["adds": "unavailable"])
            let failing = try await bob.sendText("failing-line", to: room)
            try await scenario.waitForPlaced([failing], account: account, through: agent)
            _ = try await eventuallyFinds("an add fails", timeout: .seconds(60), interval: .milliseconds(100)) {
                agent.channel.events(named: "presenter").first { (try? $0.data.decode(String.self, at: "call")) == "addFailed" }
            }
            let addsWhileFailing = try center.eventAdds(containing: "failing-line").count
            try await agent.command("presenterFailure", ["adds": "none"])
            try await agent.advanceAwake(by: .seconds(600), step: .seconds(60))
            let posted = try await center.waitForEvents(["failing-line"], timeout: .seconds(120))

            // Assert
            #expect(addsWhileFailing == 0)
            #expect(posted["failing-line"]?.count == 1)
        }
    }

    /// `reconciler`: while every add fails, the owner's reconciler retries a decided message and the line answers
    /// `working` (a retry is a pass due on the host clock, so no change made then is safe from it); once adds succeed
    /// and the retried pass posted the message, the line answers `settled` with the safety pass ahead (PN 4.4).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func reconcilerLineIsWorkingWhileAPassRetriesAndSettledOnceItPosted() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("reconcilerline", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            try await agent.command("presenterFailure", ["adds": "unavailable"])
            let failing = try await bob.sendText("retrying-line", to: room)
            try await scenario.waitForPlaced([failing], account: account, through: agent)
            _ = try await eventuallyFinds("an add fails", timeout: .seconds(60), interval: .milliseconds(100)) {
                agent.channel.events(named: "presenter").first { (try? $0.data.decode(String.self, at: "call")) == "addFailed" }
            }

            // Act
            let whileRetrying = try await agent.command("reconciler", ["account": .string(account.key.rawValue)]).decode(String.self, at: "state")
            try await agent.command("presenterFailure", ["adds": "none"])
            try await agent.advanceAwake(by: .seconds(600), step: .seconds(60))
            let posted = try await center.waitForEvents(["retrying-line"], timeout: .seconds(120))
            let timedPass = try await agent.waitForSettledReconciler(of: account.key, clear: .zero)

            // Assert
            #expect(whileRetrying == "working")
            #expect(posted["retrying-line"]?.count == 1)
            #expect(timedPass > .zero && timedPass <= PresentationReconciler.safetyInterval)
        }
    }

    /// `repair`: DC's `sync.repairRoom` runs for the room, which re-reads its state at the server (a `/state` request
    /// for that room after the line).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func repairLineRunsTheRoomRepair() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("repairline", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let mark = try await scenario.logMark()

            // Act
            try await agent.command("repair", ["account": .string(account.key.rawValue), "room": .string(room.rawValue)])
            let stateRead = try await eventuallyFinds("the repair reads the room's state", timeout: .seconds(60), interval: .milliseconds(200)) {
                try await scenario.proxy.log(since: mark).first { entry in
                    (entry.path.removingPercentEncoding ?? entry.path).contains("/rooms/\(room.rawValue)/state") && entry.status == 200
                }
            }

            // Assert
            #expect(stateRead.method == "GET")
        }
    }

    /// `paginate`: in a muted room (no notification gap fill, PN-S48) a gappy batch leaves a gap at the live end; one
    /// scroll pages it and places the messages behind it.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func paginateLineFillsTheVisibleGap() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("paginateline", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            try await PushRules.mute(room, for: account.user, in: scenario)
            let gate = try await Offline.begin(scenario, account: account, through: agent) { try await bob.sendText("flush-paginate", to: room) }
            let history = try await bob.sendBurst(60, prefix: "behind-gap", to: room)
            let latest = try await bob.sendText("live-end-paginate", to: room)
            try await gate.end(waking: [agent])
            try await scenario.waitForPlaced([latest], account: account, through: agent)
            let placedBefore = try await agent.eventStates(history, account: account.key).filter { $0.placements > 0 }.count

            // Act
            let answer = try await agent.command(
                "paginate", ["account": .string(account.key.rawValue), "room": .string(room.rawValue), "pages": 1, "visibleItems": 100])
            let placedAfter = try await agent.eventStates(history, account: account.key).filter { $0.placements > 0 }.count
            let demands = try answer.member("demands").elements()

            // Assert
            #expect(placedBefore < history.count)
            #expect(placedAfter == history.count)
            #expect(demands.count == 1)
            #expect(try demands.first?.decode(Int64.self, at: "placed") ?? 0 >= Int64(history.count - placedBefore))
        }
    }

    /// `paginate` then a handover: the controller the line built belongs to the agent's lease, so once an app-role
    /// host took the account the agent's census finds nothing of that lease alive (PN 1.15, MP14). A controller kept by
    /// the host held the lease's writer, feed and custody until a later line saw a new lease.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func paginateLineLeavesNothingOfItsLeaseAfterAHandover() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("paginatelease", through: agent)
            let paginated = try await agent.waitForOwning(account.key)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            try await agent.command("paginate", ["account": .string(account.key.rawValue), "room": .string(room.rawValue), "pages": 1])

            // Act
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(account.key)
            try await eventually("the agent's census sees its lease ended", timeout: .seconds(30), interval: .milliseconds(100)) {
                try await agent.leases().allSatisfy { $0.ended || $0.generation != paginated }
            }
            let leftovers = try await agent.leftoverLeases()

            // Assert
            #expect(leftovers == [])
        }
    }

    /// `prune` at retention zero: the presented row of a notification the user dismissed (terminal, PN 1.7.1) is
    /// deleted, while the delivered one stays.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func pruneLineDeletesTerminalRowsAtLoweredRetention() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("pruneline", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            try await bob.sendText("dismissed-prune", to: room)
            let dismissed = try #require(try await center.waitForEvents(["dismissed-prune"])["dismissed-prune"]?.first).request.identifier
            try center.dismiss(dismissed)
            try await bob.sendText("kept-prune", to: room)
            let kept = try #require(try await center.waitForEvents(["kept-prune"])["kept-prune"]?.first).request.identifier
            let store = StoreRows(account, in: scenario)
            let before = try await eventuallyFinds("the dismissal is recorded", timeout: .seconds(90), interval: .milliseconds(200)) {
                let states = try store.presentedStates()
                return states[dismissed.rawValue] == .dismissed ? states : nil
            }

            // Act
            let answer = try await agent.command("prune", ["account": .string(account.key.rawValue), "retainedDecisions": 0, "retainedCommits": 0])
            let after = try store.presentedStates()

            // Assert
            #expect(before[kept.rawValue] != nil)
            #expect(after[dismissed.rawValue] == nil)
            #expect(after[kept.rawValue] == before[kept.rawValue])
            #expect(try answer.decode(Int64.self, at: "deleted") >= 1)
        }
    }

    /// `identity`: once the owner's silent bootstrap (EI 1.12's `crossSigningReady` item) published the identity,
    /// `setupRecovery` runs in the owner and answers the new key, the key a host started later answers for `status`;
    /// that key is the server's default key and holds the cross-signing secrets (EI's checker).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(4)))
    func identityLineSetsUpRecoveryAndAnswersTheNotedKeyAfterARestart() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("identityline", through: app)

            try await scenario.waitForCrossSigning(of: account, through: app)

            // Act
            let setup = try await app.identity("setupRecovery", account: account)
            try await app.quit()
            let restarted = try await scenario.launch(.app)
            try await restarted.waitForOwning(account.key)
            let status = try await restarted.identity("status", account: account)
            let key = try setup.decode(String.self, at: "key")
            let verdict = try await IdentityChecker.with(account.user, in: scenario) { checker in try await checker.check(keys: [key]) }

            // Assert
            #expect(try setup.decode(String.self, at: "outcome") == "succeeded")
            #expect(try status.decode(String.self, at: "outcome") == "succeeded")
            #expect(try status.decode(String.self, at: "key") == key)
            #expect(verdict.defaultKey != nil)
            #expect(verdict.keyIds["m.cross_signing.master"] == Set([verdict.defaultKey].compactMap { $0 }))
        }
    }
}
