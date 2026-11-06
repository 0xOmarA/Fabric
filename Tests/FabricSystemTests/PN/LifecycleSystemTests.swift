import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Processes, sessions and responses across the account's life (PN 1.2, 1.3, 1.8.5, 1.8.7; PN-S33, PN-S41, PN-S56,
/// PN-S57; C12, C55, C66).
@Suite(.serialized, .scratchDirectory)
struct LifecycleSystemTests {
    /// PN-S33 at the process boundary: with an agent and an app on one root, a second app copy is refused at its
    /// start (`app.lock` is held: it writes `failed` with `roleLockHeld` and exits with `EX_SOFTWARE`, owning nothing),
    /// and while bob sends three messages, each answering the app's parked long poll, the account keeps one long poll at
    /// a time: the app's listener never had two of its `/sync` requests in flight, the agent standing by sent none, and
    /// the app stores each message once and keeps running. The 100 room keys of PN-S33, each opening one message once,
    /// are owed in process (scripts/test-verdicts.txt).
    @Test func secondAppCopyIsRefusedAndTheAccountKeepsOneLongPollAtATime() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let bob = try await rig.tenant.registerUser(prefix: "bob")
            let alice = try await rig.tenant.registerUser(prefix: "alice")
            let room = try await rig.room(createdBy: bob, joining: [alice])
            let agent = try await rig.launch(.agent)
            let app = try await rig.launch(.app)
            let account = try await rig.signIn(alice, through: app)
            _ = try await app.waitForOwning(account.key)
            try await rig.settle()

            // Act
            let secondCopy = try await rig.start(expectingRefusal: .app)
            var sent: [EventId] = []
            for index in 0..<3 {
                let poll = try await app.parkedPoll()
                sent.append(try await rig.post("one long poll \(index)", to: room, as: bob, transaction: "one-poll-\(index)"))
                try await app.waitForAnswer(to: poll)
                try await rig.settle()
            }
            let appSyncs = try await app.listener.counters().sync(token: alice.accessToken, since: .present)
            let agentSyncs = try await agent.listener.counters().syncs.filter { $0.token == alice.accessToken }
            let placed = try await app.eventStates(sent, account: account.key)

            // Assert
            #expect(secondCopy == .refused(reasons: ["roleLockHeld"], exit: .exited(EX_SOFTWARE)))
            #expect(appSyncs?.maxInFlight == 1)
            #expect((appSyncs?.total ?? 0) > 3)
            #expect(agentSyncs.isEmpty)
            #expect(placed.map(\.placements) == [1, 1, 1])
            #expect(!app.system.hasExited)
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
    @Test(.timeLimit(.minutes(8)), arguments: LogoutCase.allCases)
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
    @Test(.timeLimit(.minutes(6)))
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

    /// PN-S56, with agent access off (agent access 2.3; the shipped default `on` makes the agent serve on demand instead):
    /// background delivery switched off (the host's `notificationSettings` line) while agent-posted notifications
    /// are visible: the app's reconciler withdraws them when they are read elsewhere, the agent stops once the app
    /// quits, an agent started by hand while the preference is off owns nothing (dormant), and once the preference is
    /// switched on again that agent owns. The agent's `dormant` event is the sync point: it reports the standing it
    /// read at launch, and a dormant agent starts no runtime until a re-read finds the preference on.
    @Test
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
            try await app.command("notificationSettings", ["agentAccess": "off"])
            try await app.command("notificationSettings", ["account": .string(account.key.rawValue), "backgroundDelivery": "off"])
            try await SecondSession.login(account.user, in: scenario).receipt(event, in: room)
            try await center.waitUntilGone(containing: "agent-posted-s56")
            try await app.quit()
            let stopped = try await agent.controller.process.waitForExit()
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
            #expect(stopped == .exited(EXIT_SUCCESS))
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
    @Test(.timeLimit(.minutes(6)), arguments: ResponsePlace.allCases)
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

    /// PN-S34 on manual time, for each holder the app's escalation meets. `stopped`: the agent owner is stopped with
    /// `SIGSTOP`; an app launched on the root waits through 2 minutes and 2 hours of its awake time and 2 hours of
    /// machine sleep, each settled: its escalation probes the holder (its `holderProbe` events, PN 4.4), finds it
    /// stopped every time and never signals it, so the agent is still alive and the app owns nothing; once resumed the
    /// agent yields as asked and keeps running. `ignoresYields`: the agent owns but does not yield when asked
    /// (`--ignore-yields`); 8 s of the app's awake time after its launch the app has probed nothing and owns nothing,
    /// and at 10 s it probes the holder once, finds the headless role and sends it `SIGTERM`, the agent's stop path
    /// quits it cleanly, and the app owns with the next generation.
    @Test(arguments: EscalationHolder.allCases)
    func escalationSignalsOnlyARunningHolderOnManualTime(holder: EscalationHolder) async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let agent = try await rig.launch(.agent, arguments: holder.agentArguments)
            let account = try await rig.signIn("escalation", through: agent)
            let first = try await agent.waitForOwning(account.key)
            try await rig.settle()

            // Act
            let outcome = try await holder.run(rig: rig, agent: agent, account: account.key, first: first)

            // Assert
            #expect(outcome.probesWhileHeld == holder.expectedProbesWhileHeld)
            #expect(!outcome.ownedWhileHeld)
            #expect(outcome.next == first + 1)
            #expect(outcome.agentYields == holder.expectedYields)
            #expect(outcome.agentExit == holder.expectedExit)
        }
    }

    /// Cross-process visibility of the inbox (backbone 3.5; C3): the app owns the account and the agent stands by on
    /// `app.lock`; a send the agent writes into the account's inbox reaches the app through the relayed signal, the app
    /// imports it and sends it, and once the rig settled the server holds it exactly once with the transaction ID the
    /// agent gave it, the app's store holds it once, and the agent never owned.
    @Test func inboxCommandOfTheStandbyAgentIsSentOnceByTheOwningApp() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let bob = try await rig.tenant.registerUser(prefix: "bob")
            let alice = try await rig.tenant.registerUser(prefix: "alice")
            let room = try await rig.room(createdBy: bob, joining: [alice])
            let app = try await rig.launch(.app)
            let account = try await rig.signIn(alice, through: app)
            _ = try await app.waitForOwning(account.key)
            let agent = try await rig.launch(.agent)
            try await rig.settle()
            let poll = try await app.parkedPoll()

            // Act
            let sent = try await agent.submitSend("from the standby agent", to: room, account: account.key)
            try await rig.settle()
            let atServer = try await rig.messages(in: room, as: alice).filter { $0.body == "from the standby agent" }
            try await app.waitForAnswer(to: poll)
            try await rig.settle()
            let stored = try await app.timeline(of: room, account: account.key).filter { entry in atServer.contains { $0.event == entry.event } }

            // Assert
            #expect(atServer.map(\.transaction) == [sent.transaction])
            #expect(stored.map(\.event) == atServer.map(\.event))
            #expect(agent.ownership(of: account.key).allSatisfy { $0.state != "owning" })
        }
    }

    /// C66 at the process boundary: the agent stands by on `app.lock` while the app owns the account and has posted a
    /// notification of bob's message (its reconciler's pass runs once the coalescing window passed); the user signs out
    /// in the app (the host's `logout` line) and the app quits at once. Once the rig settled, the agent never owned the
    /// logging-out account, the wipe completed (the account's directory is gone) and none of the account's
    /// notifications is delivered.
    @Test func agentStandingByNeverOwnsTheAccountTheQuittingAppSignedOutAndTheWipeCompletes() async throws {
        try await ProcessRig.with { rig in
            // Arrange
            let bob = try await rig.tenant.registerUser(prefix: "bob")
            let alice = try await rig.tenant.registerUser(prefix: "alice")
            let room = try await rig.room(createdBy: bob, joining: [alice])
            let agent = try await rig.launch(.agent)
            let app = try await rig.launch(.app)
            let account = try await rig.signIn(alice, through: app)
            _ = try await app.waitForOwning(account.key)
            try await rig.settle()
            let poll = try await app.parkedPoll()
            try await rig.post("before-logout-c66", to: room, as: bob, transaction: "before-logout-c66")
            try await app.waitForAnswer(to: poll)
            try await rig.settle()
            try await rig.advance(by: PresentationReconciler.coalescing)
            try await rig.settle()
            let center = CenterRecords(file: rig.center)
            let postedBefore = try center.isDelivered(containing: "before-logout-c66")
            let directory = rig.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)

            // Act
            try await app.command("logout", ["account": .string(account.key.rawValue)])
            try await app.quit()
            try await rig.settle()
            let agentOwned = agent.ownership(of: account.key).contains { $0.state == "owning" }
            let directoryLeft = FileManager.default.fileExists(atPath: directory.path(percentEncoded: false))
            let delivered = try center.state().delivered.filter { $0.request.identifier.rawValue.hasPrefix(NotificationIdentifier.accountPrefix(account.key)) }

            // Assert
            #expect(postedBefore)
            #expect(!agentOwned)
            #expect(!directoryLeft)
            #expect(delivered.isEmpty)
        }
    }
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

/// The holders PN-S34's escalation meets.
enum EscalationHolder: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The agent owner is stopped with `SIGSTOP`.
    case stopped
    /// The agent owner runs but ignores yield requests (`--ignore-yields`).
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

    /// The app's probes of the agent while it held the account. A stopped holder is probed once per 10 s of the app's
    /// awake time (YieldEscalation's idle threshold, polled each second), so 12 times in 2 minutes and 720 times in 2
    /// hours, never in machine sleep, which moves no awake clock, and found stopped each time; a running holder is not
    /// probed before the threshold.
    var expectedProbesWhileHeld: ProbeTally {
        switch self {
        case .stopped: ProbeTally(perStep: [12, 720, 0], answers: ["unconfirmed"])
        case .ignoresYields: ProbeTally(perStep: [0], answers: [])
        }
    }

    /// The reasons of the agent's yields.
    var expectedYields: [String] {
        switch self {
        case .stopped: ["requested"]
        case .ignoresYields: ["terminating"]
        }
    }

    /// How the agent process ended: still running when stopped and resumed; a clean exit after `SIGTERM`.
    var expectedExit: ProcessExit? {
        switch self {
        case .stopped: nil
        case .ignoresYields: .exited(EXIT_SUCCESS)
        }
    }

    /// Runs the case from an agent that owns `account` with `first`, settled.
    func run(rig: ProcessRig, agent: ProcessRigHost, account: AccountKey, first: Int64) async throws -> EscalationOutcome {
        switch self {
        case .stopped:
            try await rig.stop(agent, holdingNone: QuietStop.locks(of: account, root: rig.root))
            let app = try await rig.launch(.app)
            try await rig.settle()
            var perStep: [Int] = []
            for step in [EscalationStep.awake(.seconds(120)), .awake(.seconds(7_200)), .asleep(.seconds(7_200))] {
                let before = app.probes(of: agent.pid).count
                try await step.take(on: rig)
                perStep.append(app.probes(of: agent.pid).count - before)
            }
            let answers = Set(app.probes(of: agent.pid))
            let owned = app.ownership(of: account).contains { $0.state == "owning" }
            try await rig.resume(agent)
            try await rig.settle()
            let next = try await app.waitForOwning(account, after: first)
            try await agent.waitForLeaseEnd(account, generation: first)
            return EscalationOutcome(
                probesWhileHeld: ProbeTally(perStep: perStep, answers: answers), ownedWhileHeld: owned, next: next,
                agentYields: agent.yieldReasons(of: account), agentExit: agent.system.controller.process.exit)
        case .ignoresYields:
            let app = try await rig.launch(.app)
            try await rig.settle()
            try await rig.advance(by: .seconds(8))
            let answers = app.probes(of: agent.pid)
            let tally = ProbeTally(perStep: [answers.count], answers: Set(answers))
            let owned = app.ownership(of: account).contains { $0.state == "owning" }
            try await rig.advance(by: .seconds(2))
            let next = try await app.waitForOwning(account, after: first)
            let exit = await agent.system.controller.process.exited()
            let probes = app.probes(of: agent.pid)
            guard probes == ["headlessRole"] else {
                throw HarnessFailure.malformed(what: "the app's probes of the agent at the escalation", reason: "\(probes)")
            }
            return EscalationOutcome(
                probesWhileHeld: tally, ownedWhileHeld: owned, next: next, agentYields: agent.yieldReasons(of: account), agentExit: exit)
        }
    }
}

/// One move of the rig's clocks in PN-S34's `stopped` case, settled.
private enum EscalationStep {
    /// Awake time of every host.
    case awake(Duration)
    /// Machine sleep: only the continuous clocks.
    case asleep(Duration)

    /// Moves the clocks and settles.
    func take(on rig: ProcessRig) async throws {
        switch self {
        case .awake(let duration): try await rig.advance(by: duration)
        case .asleep(let duration): try await rig.sleepMachine(for: duration)
        }
        try await rig.settle()
    }
}

/// What a PN-S34 case observed.
struct EscalationOutcome: Sendable {
    /// The app's probes of the agent while the agent held the account.
    let probesWhileHeld: ProbeTally
    /// The app owned while the agent held the account.
    let ownedWhileHeld: Bool
    /// The app's generation once it owned.
    let next: Int64
    /// The reasons of the agent's yields.
    let agentYields: [String]
    /// How the agent process ended, `nil` while it runs.
    let agentExit: ProcessExit?
}

/// The app's `holderProbe` events about the agent over the steps of a PN-S34 case.
struct ProbeTally: Sendable, Equatable {
    /// How many probes each step of the clocks brought.
    let perStep: [Int]
    /// The answers they gave.
    let answers: Set<String>
}

extension HostEndpoint {
    /// The answers of the host's `holderProbe` events about process `pid`, oldest first.
    func probes(of pid: Int32) -> [String] {
        events(named: "holderProbe").filter { (try? $0.data.decode(Int64.self, at: "pid")) == Int64(pid) }
            .compactMap { try? $0.data.decode(String.self, at: "answer") }
    }
}
