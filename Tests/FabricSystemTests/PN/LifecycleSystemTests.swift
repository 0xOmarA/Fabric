import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Processes, sessions and responses across the account's life (PN 1.2, 1.3, 1.8.5, 1.8.7; PN-S33, PN-S34, PN-S41,
/// PN-S56, PN-S57; C12, C55, C66).
@Suite(.serialized, .scratchDirectory)
struct LifecycleSystemTests {
    /// PN-S33: with an agent and an app on one root, a second app copy is refused (`app.lock` is held: it exits without
    /// owning anything), the account keeps one long poll per device at the proxy, and 100 encrypted messages, each in a
    /// Megolm session of its own (100 room keys over to-device), are all decrypted once.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(8)))
    func twoAppCopiesAndTheAgentKeepOneSyncPerDevice() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            _ = try await scenario.launch(.agent)
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("copies", through: app)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            try await scenario.proxy.resetCounters()

            // Act
            let secondCopy = await SecondAppCopy.launch(in: scenario)
            var events: [EventId] = []
            for index in 0..<100 {
                _ = try await bob.peer.send("ext_ei_rotate", ["room": .string(room.rawValue)])
                events.append(try await bob.sendText(BurstText.text("copies-s33", index), to: room))
            }
            try await scenario.waitForDecrypted(events, account: account, through: app, timeout: .seconds(180))
            let decrypted = try await app.eventStates(events, account: account.key).filter { $0.body != nil }.count
            let sessions = try await app.probe("megolmSessions", account: account.key).member("sessions").elements().count
            let syncs = try await scenario.proxy.counters().sync(token: account.user.accessToken, since: .present)

            // Assert
            #expect(secondCopy.refused)
            #expect(syncs?.maxInFlight == 1)
            #expect(decrypted == 100)
            #expect(sessions >= 100)
            #expect(!app.hasExited)
        }
    }

    /// PN-S34. `stopped`: the agent owner is stopped (`SIGSTOP`) at a moment it holds no write lock of the root's or the
    /// account's databases and no `app.lock` probe (`QuietStop`), since the app's startup would end `busy` on a write
    /// lock the frozen agent kept; an app launches and waits through two minutes of its
    /// awake time and a two-hour clock jump without acquiring and without ending the stopped agent: the sync point is
    /// the app's escalation probing the stopped holder once more after the jump (its `holderProbe` event, PN 4.4), so
    /// the app has acted on the jump; on `SIGCONT` the agent yields as asked (its `yielding(requested)` state, then
    /// `observing`, while it keeps running: it never received `SIGTERM`) and the app owns. `ignoresYields`: an agent that
    /// ignores yield requests (the host's `--ignore-yields`) and has nothing to commit still owns after 8 s of the app's
    /// awake time since it asked, and gets `SIGTERM` after 10 s.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)), arguments: StoppedOwner.allCases)
    func stoppedOwnerKeepsOwnershipAndEscalationOnlySignals(owner: StoppedOwner) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent, arguments: owner.agentArguments)
            let account = try await scenario.signedIn("stopped", through: agent)

            // Act
            let outcome = try await owner.run(agent: agent, account: account, scenario: scenario)

            // Assert
            #expect(outcome.appAcquiredWhileBlocked == false)
            #expect(outcome.appOwnsAtEnd)
            #expect(outcome.agentEnding == owner.expectedAgentEnding)
        }
    }

    /// PN-S41. `wipe`: notifications posted by both roles; logout (the host's `logout` line) with the agent owning, nio
    /// sending throughout and the network blocked: after the wipe none of the account's identifiers is delivered and none
    /// appears afterwards. `wipeKilledBeforeDeletion`: the same logout, the agent killed at the crash point
    /// `notify.afterNotificationWipeBeforeDelete` (the account directory still in place); one of the account's notifications
    /// is shown again meanwhile (a platform removal the kill lost), and the next agent repeats the removal at resume:
    /// the directory goes and nothing of the account is delivered. `softLoggedOut`: every request answered
    /// `M_UNKNOWN_TOKEN` with `soft_logout`; the account's three delivered notifications survive ten agent restarts and
    /// an app launch, still delivered, never removed, and none recorded dismissed: each of those owners runs a
    /// reconciler pass to its end (its `activity` events, PN 4.4) before the next step, so every one had the chance to
    /// remove or dismiss them.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(8)), arguments: LogoutCase.allCases)
    func logoutRemovesEveryNotificationOfTheAccount(logout: LogoutCase) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("logout", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            let texts = ["one-s41", "two-s41", "three-s41"]
            for text in texts {
                try await bob.sendText(text, to: room)
            }
            let posted = try await center.waitForEvents(texts)

            // Act
            let outcome = try await logout.run(scenario: scenario, account: account, agent: agent, bob: bob, room: room, posted: posted)

            // Assert
            #expect(outcome.deliveredAfter == logout.expectedDelivered)
            #expect(outcome.addsAfter == 0)
            #expect(outcome.dismissedRows == 0)
            #expect(outcome.killedBeforeDeletion == logout.killsBeforeDeletion)
        }
    }

    /// PN-S41, the prefix sweep: two accounts with delivered notifications, every host stopped. One account's store is
    /// deleted as a crash would leave it (its directory gone; the next agent's custody check retires it); the other's
    /// registry stage is rewritten to a code a newer build would write, which this build reads as `unknown`. At the
    /// next start (the app's) the sweep removes every notification of the deleted store, and neither that start nor the
    /// agent's sweeps the account in the unknown stage: its notifications stay delivered, none recorded dismissed, and
    /// no process owns it.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func prefixSweepCleansADeletedStoreAndNeverAnUnknownStage() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let deleted = try await scenario.signedIn("deletedstore", through: agent)
            let newer = try await scenario.signedIn("newerstage", through: agent)
            let bob = try await scenario.peer("bob")
            let deletedRoom = try await scenario.sharedRoom(deleted, with: bob, encryption: .plain)
            let newerRoom = try await scenario.sharedRoom(newer, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            try await bob.sendText("deleted-store-s41", to: deletedRoom)
            try await bob.sendText("newer-stage-s41", to: newerRoom)
            let posted = try await center.waitForEvents(["deleted-store-s41", "newer-stage-s41"])
            try await agent.quit()
            try FileManager.default.removeItem(at: scenario.root.appending(path: "accounts/\(deleted.key.rawValue)", directoryHint: .isDirectory))
            try RegistryRows.setStage(RegistryRows.newerBuildStage, of: newer.key, in: scenario)

            // Act
            let retiring = try await scenario.launch(.agent)
            _ = try await eventuallyFinds("the account without a store is retired", timeout: .seconds(60), interval: .milliseconds(200)) {
                try await retiring.stage(of: deleted.key).flatMap { $0.hasPrefix("retired") ? $0 : nil }
            }
            let agentOwnedNewer = retiring.ownership(of: newer.key).contains { $0.state == "owning" }
            let app = try await scenario.launch(.app)
            try await center.waitUntilGone(containing: "deleted-store-s41")
            let state = try center.state()
            let newerIdentifiers = try #require(posted["newer-stage-s41"]).identifiers
            let appOwnedNewer = app.ownership(of: newer.key).contains { $0.state == "owning" }

            // Assert
            #expect(!newerIdentifiers.isEmpty)
            #expect(newerIdentifiers.allSatisfy { state.isDelivered($0) })
            #expect(try newerIdentifiers.allSatisfy { try !center.wasDismissed($0) })
            #expect(!state.delivered.contains { $0.request.identifier.rawValue.hasPrefix(NotificationIdentifier.accountPrefix(deleted.key)) })
            #expect(!agentOwnedNewer)
            #expect(!appOwnedNewer)
        }
    }

    /// PN-S56: background delivery switched off (the host's `notificationSettings` line) while agent-posted notifications
    /// are visible: the app's reconciler withdraws them when they are read elsewhere, the agent stops once the app
    /// quits, an agent started by hand while the preference is off owns nothing (dormant), and once the preference is
    /// switched on again that agent owns. The agent's `dormant` event is the sync point: it reports the standing it
    /// read at launch, and a dormant agent starts no runtime until a re-read finds the preference on.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func backgroundDeliveryOffLeavesNoSyncingAgent() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("background", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            let event = try await bob.sendText("agent-posted-s56", to: room)
            try await center.waitForEvents(["agent-posted-s56"])
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(account.key)

            // Act
            try await app.command("notificationSettings", ["account": .string(account.key.rawValue), "backgroundDelivery": "off"])
            try await SecondSession.login(account.user, in: scenario).receipt(event, in: room)
            try await center.waitUntilGone(containing: "agent-posted-s56")
            try await app.quit()
            let stopped = (try? await withinDeadline("the agent to stop", timeout: .seconds(30)) { await agent.controller.process.exited() }) != nil
            let byHand = try await scenario.launch(.agent)
            _ = try await byHand.channel.waitForEvent(named: "dormant")
            let ownedWhileOff = byHand.ownership(of: account.key).contains { $0.state == "owning" }
            let again = try await scenario.launch(.app)
            try await again.command("notificationSettings", ["account": .string(account.key.rawValue), "backgroundDelivery": "on"])
            try await again.quit()
            try await byHand.waitForOwning(account.key)

            // Assert
            #expect(try center.removers(of: try center.identifier(containing: "agent-posted-s56")) == ["app"])
            #expect(!ownedWhileOff)
            #expect(stopped)
        }
    }

    /// PN-S57, for each place a response can be delivered (the UI role; the headless role while the UI runs; the
    /// headless role alone): reply, Mark as Read and Decline each submit exactly one command (the reply, the receipt and
    /// the call reject reach the server once each), and
    /// the click asks for exactly one activation (navigation in process in the UI role, one relayed launch in the
    /// headless role), the other responses for none. The router's outcome of each response is kept: the three commands
    /// must have been submitted to the inbox before anything waits on the server, so a reply that never arrives is told
    /// apart from one the router opened the window for instead. Every effect is read from the server (the reply among
    /// the room's messages, not from the event stream of bob's client).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)), arguments: ResponsePlace.allCases)
    func notificationResponseIsHandledWhicheverRoleReceivesIt(place: ResponsePlace) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let hosts = try await place.start(scenario)
            let account = try await scenario.signedIn("responses", through: hosts.owner)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            try await bob.sendText("click-s57", to: room)
            try await bob.sendText("reply-s57", to: room)
            let readEvent = try await bob.sendText("read-s57", to: room)
            try await bob.send("m.call.invite", CallEvents.invite(callID: "s57", lifetime: 60_000), to: room)
            let posted = try await center.waitForEvents(["click-s57", "reply-s57", "read-s57"])
            let ring = try await center.waitForAdd("the ring") { $0.kind == .ring }

            // Act
            let outcomes = ResponseOutcomes(
                click: try await hosts.receiver.respond(to: try #require(posted["click-s57"]?.first), action: "defaultClick"),
                reply: try await hosts.receiver.respond(to: try #require(posted["reply-s57"]?.first), action: "reply", text: "answer-s57"),
                markRead: try await hosts.receiver.respond(to: try #require(posted["read-s57"]?.first), action: "markRead"),
                decline: try await hosts.receiver.respond(to: ring, action: "decline"))
            try #require(outcomes.submittedEveryCommand, "the router's outcomes: \(outcomes)")
            try await eventually("the reply reaches the server", timeout: .seconds(60), interval: .milliseconds(300)) {
                try await scenario.sentBodies(in: room, by: account, viewer: bob.account).contains("answer-s57")
            }
            _ = try await scenario.waitForCallEvent("m.call.reject", callID: "s57", in: room, as: bob.account)
            let receipt = try await eventuallyFinds("the receipt reaches the server", timeout: .seconds(60), interval: .milliseconds(300)) {
                try await scenario.ownReceipt(of: account.user.userID, in: room, observer: try await SecondSession.login(account.user, in: scenario).account)
            }
            let replies = try await scenario.sentBodies(in: room, by: account, viewer: bob.account).filter { $0 == "answer-s57" }
            let rejects = try await scenario.serverMessages(in: room, as: bob.account).filter { (try? $0.decode(String.self, at: "type")) == "m.call.reject" }
            let activations = hosts.receiver.channel.events(named: place.activationEvent).count

            // Assert
            #expect(outcomes.click.hasPrefix("activated("))
            #expect(rejects.count == 1)
            #expect(replies.count == 1)
            #expect(receipt == readEvent)
            #expect(activations == 1)
        }
    }

    /// C66: the user signs out in the app (the host's `logout` line) while the agent stands by blocked on the account's
    /// lock, and the app quits at once: the agent never owns the logging-out account, the wipe completes (the account's
    /// directory is gone) and no notification of the account is delivered.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func agentStandbyNeverOwnsLoggingOutAccountAndWipeCompletes() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("standby", through: app)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            try await bob.sendText("before-logout-c66", to: room)
            try await center.waitForEvents(["before-logout-c66"])
            let directory = scenario.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)

            // Act
            try await app.command("logout", ["account": .string(account.key.rawValue)])
            try await app.quit()
            try await eventually("the wipe completes", timeout: .seconds(120), interval: .milliseconds(200)) {
                !FileManager.default.fileExists(atPath: directory.path(percentEncoded: false))
            }
            let agentOwned = agent.ownership(of: account.key).contains { $0.state == "owning" }
            let delivered = try center.state().delivered.filter { $0.request.identifier.rawValue.hasPrefix(NotificationIdentifier.accountPrefix(account.key)) }

            // Assert
            #expect(!agentOwned)
            #expect(delivered.isEmpty)
        }
    }
}

/// A second app host on a root whose `app.lock` is held: the host's start refuses it.
struct SecondAppCopy: Sendable {
    /// The launch was refused (the process ended before it was ready).
    let refused: Bool

    /// Tries to launch a second app host.
    static func launch(in scenario: SystemScenario) async -> SecondAppCopy {
        do {
            let copy = try await scenario.launch(.app)
            try await copy.quit()
            return SecondAppCopy(refused: false)
        } catch {
            return SecondAppCopy(refused: true)
        }
    }
}

/// The owners of PN-S34.
enum StoppedOwner: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The agent is stopped with `SIGSTOP`.
    case stopped
    /// The agent ignores yield requests.
    case ignoresYields

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The agent's extra command line.
    var agentArguments: [String] {
        switch self {
        case .stopped: []
        case .ignoresYields: ["--ignore-yields", "true"]
        }
    }

    /// How the agent's ownership ends.
    var expectedAgentEnding: AgentEnding {
        switch self {
        case .stopped: .yielded
        case .ignoresYields: .terminated
        }
    }

    /// Runs the case.
    func run(agent: SystemHost, account: SystemAccount, scenario: SystemScenario) async throws -> StoppedOutcome {
        switch self {
        case .stopped:
            try await agent.stopHoldingNoLock(QuietStop.locks(of: account, in: scenario))
            let app = try await scenario.launch(.app)
            try await app.advanceAwake(by: .seconds(120), step: .seconds(10))
            try await app.command("advanceClock", ["milliseconds": 7_200_000])
            let probesBeforeJump = app.holderProbes().count
            try await app.advanceAwake(by: .seconds(12), step: .seconds(2))
            try await eventually("the app's escalation probes the stopped agent after the clock jump", timeout: .seconds(60), interval: .milliseconds(20)) {
                app.holderProbes().dropFirst(probesBeforeJump).contains { $0.pid == agent.pid }
            }
            let acquired = app.ownership(of: account.key).contains { $0.state == "owning" }
            try await agent.controller.resume()
            try await app.waitForOwning(account.key, timeout: .seconds(60))
            let ending = try await agent.waitForLeaseEnding(of: account.key)
            return StoppedOutcome(
                appAcquiredWhileBlocked: acquired, appOwnsAtEnd: true, agentEnding: ending == .yielded(reason: "requested") ? .yielded : .terminated)
        case .ignoresYields:
            let quiet = try await Self.quietOwner(agent, account: account, scenario: scenario)
            let app = try await scenario.launch(.app)
            try await eventually("the app asks for the account", timeout: .seconds(60), interval: .milliseconds(20)) {
                app.ownership(of: account.key).contains { $0.state == "acquiring" }
            }
            try await app.advanceAwake(by: .seconds(8), step: .seconds(2))
            let acquired = app.ownership(of: account.key).contains { $0.state == "owning" }
            try await app.advanceAwake(by: .seconds(4), step: .seconds(2))
            try await app.waitForOwning(account.key, timeout: .seconds(60))
            _ = await agent.controller.process.exited()
            try await quiet.end(waking: [app])
            return StoppedOutcome(appAcquiredWhileBlocked: acquired, appOwnsAtEnd: true, agentEnding: agent.hasExited ? .terminated : .yielded)
        }
    }
}

extension StoppedOwner {
    /// Leaves the owner `agent` nothing to receive: the silent cross-signing bootstrap of the fresh account (EI 1.12)
    /// has published the identity and signed the device, its long poll is flushed by a message and every later request
    /// swallowed (`Offline`), so no sync response or bootstrap step arrives in the escalation window. The app's
    /// escalation counts each commit it observes in the account store as the agent's liveness (PN 1.3.3), which such
    /// arrivals would keep moving. An agent that ignores yields (`--ignore-yields`) does not yield at its commit
    /// boundaries either (`BoundaryYield.never`), so the work it still finishes locally (the flush's notification, a
    /// key query it starts) cannot end its ownership before the escalation.
    static func quietOwner(_ agent: SystemHost, account: SystemAccount, scenario: SystemScenario) async throws -> Offline {
        try await scenario.waitForCrossSigning(of: account, through: agent)
        let carol = try await scenario.registerUser("carol")
        let room = try await scenario.groupRoom(named: "Quiet", by: carol, members: [account.user])
        try await scenario.waitForJoined([room], account: account, through: agent)
        return try await Offline.begin(scenario, account: account, through: agent) {
            try await scenario.sendDirect("m.room.message", ["msgtype": "m.text", "body": "flush-s34"], to: room, as: carol)
        }
    }
}

/// How a PN-S34 agent's ownership ended.
enum AgentEnding: Sendable, Equatable {
    /// It yielded and kept running.
    case yielded
    /// It was ended by a signal.
    case terminated
}

/// What a PN-S34 case observed.
struct StoppedOutcome: Sendable {
    /// The app owned while the agent still held the account.
    let appAcquiredWhileBlocked: Bool
    /// The app owns at the end.
    let appOwnsAtEnd: Bool
    /// How the agent's ownership ended.
    let agentEnding: AgentEnding
}

/// The logouts of PN-S41.
enum LogoutCase: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// A logout and its wipe.
    case wipe
    /// A logout whose journal is killed between the notifications' removal and the directory's deletion.
    case wipeKilledBeforeDeletion
    /// A soft logout that keeps everything.
    case softLoggedOut

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The account's notifications delivered at the end.
    var expectedDelivered: Int {
        switch self {
        case .wipe, .wipeKilledBeforeDeletion: 0
        case .softLoggedOut: 3
        }
    }

    /// Whether the case kills the journal after the removal, with the account directory still in place.
    var killsBeforeDeletion: Bool {
        switch self {
        case .wipe, .softLoggedOut: false
        case .wipeKilledBeforeDeletion: true
        }
    }

    /// Runs the case; `posted` are the three notifications' adds by text.
    func run(scenario: SystemScenario, account: SystemAccount, agent: SystemHost, bob: NioPeer, room: RoomId, posted: [String: [CenterAdd]])
        async throws -> LogoutOutcome
    {
        let center = CenterRecords(file: scenario.center)
        let identifiers = posted.values.flatMap { $0 }.identifiers
        let prefix = NotificationIdentifier.accountPrefix(account.key)
        switch self {
        case .wipe:
            try await Self.postFromTheApp(scenario: scenario, account: account, agent: agent, bob: bob, room: room)
            let blocked = try await scenario.proxy.addRule(.any, .blackHole)
            let addsBefore = try center.adds().count
            try await agent.command("logout", ["account": .string(account.key.rawValue)])
            let directory = scenario.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)
            try await eventually("the wipe completes", timeout: .seconds(120), interval: .milliseconds(200)) {
                !FileManager.default.fileExists(atPath: directory.path(percentEncoded: false))
            }
            try await bob.sendText("after-wipe-s41", to: room)
            try await Self.finishJournal(of: account, through: agent, unblocking: blocked, in: scenario)
            let state = try center.state()
            return LogoutOutcome(
                deliveredAfter: state.delivered.filter { $0.request.identifier.rawValue.hasPrefix(prefix) }.count,
                addsAfter: try center.adds().dropFirst(addsBefore).filter { $0.request.identifier.rawValue.hasPrefix(prefix) }.count, dismissedRows: 0,
                killedBeforeDeletion: false)
        case .wipeKilledBeforeDeletion:
            try await Self.postFromTheApp(scenario: scenario, account: account, agent: agent, bob: bob, room: room)
            let blocked = try await scenario.proxy.addRule(.any, .blackHole)
            let addsBefore = try center.adds().count
            try await agent.command("crashAt", ["rule": "notify.afterNotificationWipeBeforeDelete=terminate"])
            _ = try? await agent.command("logout", ["account": .string(account.key.rawValue)])
            let killed = try await agent.waitForCrashPoint()
            let directory = scenario.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)
            let directoryKept = FileManager.default.fileExists(atPath: directory.path(percentEncoded: false))
            let lost = try #require(posted.values.flatMap { $0 }.first)
            try SharedNotificationCenter(file: scenario.center).append(.add(lost.request, build: lost.build, presenter: Self.platform))
            let resumed = try await scenario.launch(.agent)
            try await eventually("the resumed wipe completes", timeout: .seconds(120), interval: .milliseconds(200)) {
                !FileManager.default.fileExists(atPath: directory.path(percentEncoded: false))
            }
            try await bob.sendText("after-wipe-s41", to: room)
            try await Self.finishJournal(of: account, through: resumed, unblocking: blocked, in: scenario)
            let state = try center.state()
            return LogoutOutcome(
                deliveredAfter: state.delivered.filter { $0.request.identifier.rawValue.hasPrefix(prefix) }.count,
                addsAfter: try center.adds().dropFirst(addsBefore).filter { $0.request.identifier.rawValue.hasPrefix(prefix) && $0.presenter != Self.platform }
                    .count, dismissedRows: 0, killedBeforeDeletion: killed && directoryKept)
        case .softLoggedOut:
            try await scenario.proxy.addRule(
                .any,
                .replace(
                    ReplacementResponse(status: 401, body: .json(["errcode": "M_UNKNOWN_TOKEN", "error": "soft logout", "soft_logout": true])), forward: .never))
            try await agent.command("wake")
            try await agent.waitForHealth("sessionEnded", of: account.key)
            let addsBefore = try center.adds().count
            var current = agent
            for _ in 0..<10 {
                try await current.quit()
                current = try await scenario.launch(.agent)
                try await current.waitForReconcilerPass(after: 0)
            }
            try await current.quit()
            let app = try await scenario.launch(.app)
            try await app.waitForReconcilerPass(after: 0)
            let state = try center.state()
            let dismissed = try StoreRows(account, in: scenario).presentedStates().filter { identifiers.map(\.rawValue).contains($0.key) && $0.value == .dismissed }
            return LogoutOutcome(
                deliveredAfter: identifiers.filter { state.isDelivered($0) }.count,
                addsAfter: try center.adds().dropFirst(addsBefore).filter { $0.request.identifier.rawValue.hasPrefix(prefix) && $0.alerts }.count,
                dismissedRows: dismissed.count, killedBeforeDeletion: false)
        }
    }

    /// Brings the network back (the rule `blocked` removed, `host` woken so a request the black hole swallowed is
    /// cancelled at once) and waits until `host`'s registry lists `account` no more: the journal's last step, after its
    /// server logout, removes the row, and from then on no process can own the account or post for it, so the
    /// notifications the test reads next are final (a sync point, never a fixed wait).
    private static func finishJournal(of account: SystemAccount, through host: SystemHost, unblocking blocked: ProxyRuleID, in scenario: SystemScenario)
        async throws
    {
        try await scenario.proxy.removeRule(blocked)
        try await host.command("wake")
        try await eventually("the journal removes the account", timeout: .seconds(180), interval: .milliseconds(200)) {
            try await host.stage(of: account.key) == nil
        }
    }

    /// The label of adds the test journals itself, standing for what the platform still shows.
    private static let platform = "platform"

    /// The app posts one notification while it owns, then quits, and the agent owns again: notifications of both roles.
    /// "Again" is a lease newer than the app's: the agent's ownership events still hold its first lease, so waiting for
    /// any generation would return at once and the logout could find the agent still acquiring.
    private static func postFromTheApp(scenario: SystemScenario, account: SystemAccount, agent: SystemHost, bob: NioPeer, room: RoomId) async throws {
        let before = agent.ownership(of: account.key).compactMap(\.generation).last
        let app = try await scenario.launch(.app)
        let appGeneration = try await app.waitForOwning(account.key)
        try await bob.sendText("app-posted-s41", to: room)
        try await CenterRecords(file: scenario.center).waitForEvents(["app-posted-s41"])
        try await app.quit()
        try await agent.waitForOwning(account.key, after: max(appGeneration, before ?? appGeneration))
    }
}

/// What a PN-S41 case observed.
struct LogoutOutcome: Sendable {
    /// The account's notifications delivered at the end.
    let deliveredAfter: Int
    /// The account's alerting adds after the logout began.
    let addsAfter: Int
    /// Presented rows of the three notifications recorded dismissed.
    let dismissedRows: Int
    /// The journal was killed after the removal with the account directory still in place.
    let killedBeforeDeletion: Bool
}

/// Where PN-S57's responses are delivered.
enum ResponsePlace: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The UI role.
    case uiRole
    /// The headless role while the UI runs.
    case headlessWithUI
    /// The headless role alone.
    case headlessAlone

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The event an activation produces at the receiver: in-process navigation or a relayed launch.
    var activationEvent: String {
        switch self {
        case .uiRole: "activation"
        case .headlessWithUI, .headlessAlone: "launch"
        }
    }

    /// Starts the hosts.
    func start(_ scenario: SystemScenario) async throws -> ResponseHosts {
        switch self {
        case .uiRole:
            let app = try await scenario.launch(.app)
            return ResponseHosts(owner: app, receiver: app)
        case .headlessWithUI:
            let agent = try await scenario.launch(.agent)
            let app = try await scenario.launch(.app)
            return ResponseHosts(owner: app, receiver: agent)
        case .headlessAlone:
            let agent = try await scenario.launch(.agent)
            return ResponseHosts(owner: agent, receiver: agent)
        }
    }
}

/// The router's outcome of each PN-S57 response, as the `respond` line answers it (`ResponseOutcome`'s description).
struct ResponseOutcomes: Sendable, CustomStringConvertible {
    /// The click.
    let click: String
    /// The reply.
    let reply: String
    /// Mark as Read.
    let markRead: String
    /// Decline on the ring.
    let decline: String

    /// Whether the reply, Mark as Read and Decline each recorded their command in the inbox without opening the UI.
    var submittedEveryCommand: Bool {
        [reply, markRead, decline].allSatisfy { $0.hasPrefix("submitted(") }
    }

    /// The four outcomes, named.
    var description: String {
        "click: \(click), reply: \(reply), markRead: \(markRead), decline: \(decline)"
    }
}

/// The hosts of a PN-S57 case.
struct ResponseHosts: Sendable {
    /// The account's owner (it signs the user in and imports the commands).
    let owner: SystemHost
    /// The host the platform hands the responses to.
    let receiver: SystemHost
}
