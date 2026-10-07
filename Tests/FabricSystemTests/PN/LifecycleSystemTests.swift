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
            let sessions = try await app.probe("megolmSessions", account: account.key).member("sessions").elements().count
            let syncs = try await scenario.proxy.counters().sync(token: account.user.accessToken, since: .present)

            // Assert
            #expect(secondCopy.refused)
            #expect(syncs?.maxInFlight == 1)
            #expect(sessions >= 100)
            #expect(!app.hasExited)
        }
    }

    /// PN-S34. `stopped`: the agent owner is stopped (`SIGSTOP`); an app launches and waits through two minutes of its
    /// awake time and a two-hour clock jump without acquiring and without ending the stopped agent; on `SIGCONT` the
    /// agent yields (it never received `SIGTERM`: it is still running) and the app owns. `ignoresYields`: an agent that
    /// ignores yield requests (the host's `--ignore-yields`) gets `SIGTERM` after 10 s of the app's awake time.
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
    /// appears afterwards. `softLoggedOut`: every request answered `M_UNKNOWN_TOKEN` with `soft_logout`; the account's
    /// three delivered notifications survive ten agent restarts and an app launch, still delivered, never removed, and
    /// none recorded dismissed.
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
        }
    }

    /// PN-S56: background delivery switched off (the host's `notificationSettings` line) while agent-posted notifications
    /// are visible: the app's reconciler withdraws them when they are read elsewhere, the agent stops once the app
    /// quits, an agent started by hand while the preference is off owns nothing (dormant), and once the preference is
    /// switched on again that agent owns.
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
            let stopped = await agent.controller.process.waitForExit(timeout: .seconds(30)) != nil
            let byHand = try await scenario.launch(.agent)
            try await Task.sleep(for: .seconds(5))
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
    /// headless role alone): click, reply, Mark as Read and Decline each put exactly one command in the inbox where they
    /// submit one (reply, Mark as Read, Decline: the reply, the receipt and the call reject reach the server once), and
    /// the click asks for exactly one activation (navigation in process in the UI role, one relayed launch in the
    /// headless role), the other responses for none.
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
            let importedBefore = try await hosts.owner.probe("imported", account: account.key).decode(Int64.self, at: "count")

            // Act
            _ = try await hosts.receiver.respond(to: try #require(posted["click-s57"]?.first), action: "defaultClick")
            _ = try await hosts.receiver.respond(to: try #require(posted["reply-s57"]?.first), action: "reply", text: "answer-s57")
            _ = try await hosts.receiver.respond(to: try #require(posted["read-s57"]?.first), action: "markRead")
            _ = try await hosts.receiver.respond(to: ring, action: "decline")
            _ = try await bob.waitForMessage(body: "answer-s57", timeout: .seconds(60))
            _ = try await scenario.waitForCallEvent("m.call.reject", callID: "s57", in: room, as: bob.account)
            let receipt = try await eventuallyFinds("the receipt reaches the server", timeout: .seconds(60), interval: .milliseconds(300)) {
                try await scenario.ownReceipt(of: account.user.userID, in: room, observer: try await SecondSession.login(account.user, in: scenario).account)
            }
            try await eventually("the three commands are imported", timeout: .seconds(60), interval: .milliseconds(200)) {
                try await hosts.owner.probe("imported", account: account.key).decode(Int64.self, at: "count") >= importedBefore + 3
            }
            let imported = try await hosts.owner.probe("imported", account: account.key).decode(Int64.self, at: "count") - importedBefore
            let replies = try await scenario.sentBodies(in: room, by: account, viewer: bob.account).filter { $0 == "answer-s57" }
            let activations = hosts.receiver.channel.events(named: place.activationEvent).count

            // Assert
            #expect(imported == 3)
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
            try await agent.controller.stop()
            let app = try await scenario.launch(.app)
            try await app.advanceAwake(by: .seconds(120), step: .seconds(10))
            try await app.command("advanceClock", ["milliseconds": 7_200_000])
            try await Task.sleep(for: .seconds(3))
            let acquired = app.ownership(of: account.key).contains { $0.state == "owning" }
            try await agent.controller.resume()
            try await app.waitForOwning(account.key, timeout: .seconds(60))
            try await Task.sleep(for: .seconds(2))
            return StoppedOutcome(appAcquiredWhileBlocked: acquired, appOwnsAtEnd: true, agentEnding: agent.hasExited ? .terminated : .yielded)
        case .ignoresYields:
            let app = try await scenario.launch(.app)
            try await app.advanceAwake(by: .seconds(12), step: .seconds(2))
            let acquired = app.ownership(of: account.key).contains { $0.state == "owning" } && !agent.hasExited
            try await app.waitForOwning(account.key, timeout: .seconds(60))
            _ = await agent.controller.process.waitForExit(timeout: .seconds(30))
            return StoppedOutcome(appAcquiredWhileBlocked: acquired, appOwnsAtEnd: true, agentEnding: agent.hasExited ? .terminated : .yielded)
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
    /// A soft logout that keeps everything.
    case softLoggedOut

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// The account's notifications delivered at the end.
    var expectedDelivered: Int {
        switch self {
        case .wipe: 0
        case .softLoggedOut: 3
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
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(account.key)
            try await bob.sendText("app-posted-s41", to: room)
            try await center.waitForEvents(["app-posted-s41"])
            try await app.quit()
            try await agent.waitForOwning(account.key)
            let blocked = try await scenario.proxy.addRule(.any, .blackHole)
            let addsBefore = try center.adds().count
            try await agent.command("logout", ["account": .string(account.key.rawValue)])
            let directory = scenario.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)
            try await eventually("the wipe completes", timeout: .seconds(120), interval: .milliseconds(200)) {
                !FileManager.default.fileExists(atPath: directory.path(percentEncoded: false))
            }
            try await bob.sendText("after-wipe-s41", to: room)
            try await scenario.proxy.removeRule(blocked)
            try await Task.sleep(for: .seconds(5))
            let state = try center.state()
            return LogoutOutcome(
                deliveredAfter: state.delivered.filter { $0.request.identifier.rawValue.hasPrefix(prefix) }.count,
                addsAfter: try center.adds().dropFirst(addsBefore).filter { $0.request.identifier.rawValue.hasPrefix(prefix) }.count, dismissedRows: 0)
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
                _ = try await current.channel.waitForEvent(named: "ownership", timeout: .seconds(30))
            }
            try await current.quit()
            let app = try await scenario.launch(.app)
            _ = try await app.channel.waitForEvent(named: "ownership", timeout: .seconds(30))
            try await Task.sleep(for: .seconds(5))
            let state = try center.state()
            let dismissed = try StoreRows(account, in: scenario).presentedStates().filter { identifiers.map(\.rawValue).contains($0.key) && $0.value == 4 }
            return LogoutOutcome(
                deliveredAfter: identifiers.filter { state.isDelivered($0) }.count,
                addsAfter: try center.adds().dropFirst(addsBefore).filter { $0.request.identifier.rawValue.hasPrefix(prefix) && $0.alerts }.count,
                dismissedRows: dismissed.count)
        }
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

/// The hosts of a PN-S57 case.
struct ResponseHosts: Sendable {
    /// The account's owner (it signs the user in and imports the commands).
    let owner: SystemHost
    /// The host the platform hands the responses to.
    let receiver: SystemHost
}
