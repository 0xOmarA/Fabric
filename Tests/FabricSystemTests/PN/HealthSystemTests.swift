import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Delivery health and "notifications paused" (PN 1.8.1, 1.10; PN-S13, PN-S14, PN-S38, PN-S39, PN-S42, PN-S59, BB-A21;
/// C2, C16, C52): problems become visible exactly once, lose nothing, and clear on recovery. Thresholds of awake time
/// are reached by jumping the hosts' clocks (`advanceClock`), as `FabricHost` documents.
@Suite(.serialized, .scratchDirectory)
struct HealthSystemTests {
    /// PN-S13, one scenario per permission state. `denied`: neither the agent nor the app adds anything, a never-added
    /// row is rejected after 120 s of awake time, a removal of an earlier notification still happens, both roles report
    /// `notificationsNotAuthorized`, and after the grant a new message posts while nothing rejected appears.
    /// `notDetermined`: the app host asks at start; the agent, with the user away, does not ask and reports the problem;
    /// 200 messages over two simulated days and then a grant: none of them appears and the next message posts with its
    /// sound. `presenterFailure`: adds fail for an hour, then recover: every decision of that hour still open is added
    /// passive and silent.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(8)), arguments: PermissionCase.allCases)
    func missingPermissionStopsPostingInBothRolesAndIsVisible(permission: PermissionCase) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let setup = try await permission.prepare(scenario)

            // Act
            let outcome = try await permission.run(setup, scenario: scenario)

            // Assert
            #expect(outcome.addsWhileBlocked == 0)
            #expect(outcome.problemReported)
            #expect(outcome.staleAddsAfterGrant == 0)
            #expect(outcome.postedAfterGrant)
            #expect(outcome.caseCheck)
        }
    }

    /// PN-S14: every `/sync` gets a 500, then a reset, then a stall: exactly one `syncStalled` health notice, removed
    /// once sync recovers, and the five messages nio sent during the stall are posted. Then a computed request (the
    /// fresh account's first sync) whose first byte is held six minutes over three attempts: the account reports
    /// `catchingUp(serverPreparing)` and no notice is shown.
    ///
    /// Every request of the outage follows the wake or a reset, so it is `timeout=0`, a computed request: its
    /// first-byte wait is excluded from the stall time up to 30 minutes (PN 1.10.2), and the stall needs 41 minutes of
    /// awake time (the 10-minute threshold, the 30 excluded minutes, one minute of margin). The faults are applied one
    /// after another because the proxy applies every matching rule to a request at once.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(8)))
    func stalledSyncRaisesOneHealthNoticeAndWithdrawsIt() async throws {
        try await SystemScenario.with(proxyClock: .virtual) { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("stall", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            try await agent.command("path", ["interface": "en0"])
            let serverErrors = try await scenario.addSyncFault(
                .replace(ReplacementResponse(status: 500, body: .json(["errcode": "M_UNKNOWN"])), forward: .never), times: 3)
            try await agent.command("wake")
            try await scenario.waitForSyncFault(serverErrors, times: 3) { $0.status == 500 }
            let resets = try await scenario.addSyncFault(.dropAfterForward, times: 3)
            try await scenario.waitForSyncFault(resets, times: 3) { $0.faults.contains("drop_after_forward") }
            let stall = try await scenario.proxy.addRule(SystemSync.continuation, .blackHole)
            try await eventually("a /sync request is black-holed", timeout: .seconds(90), interval: .milliseconds(100)) {
                try await scenario.proxy.pending().blackHoles >= 1
            }

            // Act
            var sent: [String] = []
            for index in 0..<5 {
                let text = BurstText.text("stalled-s14", index)
                try await bob.sendText(text, to: room)
                sent.append(text)
            }
            try await agent.advanceAwake(by: .seconds(2_460))
            try await agent.waitForHealth("syncStalled", of: account.key)
            let notice = try await center.waitForHealthNotice("syncStalled")
            try await scenario.proxy.removeRule(stall)
            try await agent.command("wake")
            try await center.waitForEvents(sent)
            try await eventually("the notice is removed", timeout: .seconds(60), interval: .milliseconds(200)) {
                try !center.state().isDelivered(notice.add.request.identifier)
            }
            let fresh = try await ComputedRequestHold.run(scenario, through: agent)

            // Assert
            #expect(try center.healthNotices().filter { $0.problem == "syncStalled" }.alertingCount == 1)
            #expect(fresh.reportedServerPreparing)
            #expect(fresh.noticesDuringHold == 0)
        }
    }

    /// PN-S38: the agent's view of the keychain is locked (its secret store answers `unavailable`): while the app runs,
    /// the app owns and posts; once it quits, the agent neither owns nor posts that account, reports
    /// `sealingKeyUnavailable`, shows a notice, and the shared keychain file is not written; when its view is unlocked,
    /// the agent owns and posts again.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func unavailableSealingKeyInTheAgentNeverWritesAndIsVisible() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            try await agent.command("keychain", ["state": "locked"])
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("locked", through: app)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            try await bob.sendText("app-s38", to: room)
            let appPost = try await center.waitForEvents(["app-s38"])
            try await app.quit()
            let keychain = try RootFiles.digests(of: ["host-keychain.json"], in: scenario.root)

            // Act
            try await agent.waitForHealth("sealingKeyUnavailable", of: account.key)
            let notice = try await center.waitForHealthNotice("sealingKeyUnavailable")
            let unowned = try await bob.sendText("unowned-s38", to: room)
            try await Task.sleep(for: .seconds(5))
            let whileLocked = try center.eventAdds(containing: "unowned-s38")
            let keychainAfter = try RootFiles.digests(of: ["host-keychain.json"], in: scenario.root)
            let ownedWhileLocked = agent.ownership(of: account.key).contains { $0.state == "owning" }
            try await agent.command("keychain", ["state": "unlocked"])
            try await agent.command("unlock")
            try await agent.waitForOwning(account.key)
            try await scenario.waitForPlaced([unowned], account: account, through: agent)
            let resumed = try await center.waitForEvents(["unowned-s38"])

            // Assert
            #expect(appPost["app-s38"]?.first?.presenter == "app")
            #expect(whileLocked.isEmpty)
            #expect(!ownedWhileLocked)
            #expect(keychainAfter == keychain)
            #expect(notice.add.presenter == "agent")
            #expect(resumed["unowned-s38"]?.first?.presenter == "agent")
        }
    }

    /// PN-S39: an account whose registry entry has no store (its directory removed while no host ran): the agent never
    /// creates a store or a device for it, makes no request with that device's token, and the account's health is
    /// degraded, with a notice.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func agentNeverCreatesAStoreOrADevice() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let app = try await scenario.launch(.app)
            let account = try await scenario.signedIn("storeless", through: app)
            try await app.quit()
            let directory = scenario.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)
            try FileManager.default.removeItem(at: directory)
            try await scenario.proxy.resetCounters()
            let mark = try await scenario.logMark()

            // Act
            let agent = try await scenario.launch(.agent)
            try await agent.waitForHealth("degraded", of: account.key)
            let notice = try await CenterRecords(file: scenario.center).waitForHealthNotice("")
            let counters = try await scenario.proxy.counters()
            let deviceRequests = try await scenario.proxy.log(since: mark).filter { $0.path.hasSuffix("/login") || $0.path.hasSuffix("/register") }

            // Assert
            #expect(!FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
            #expect(counters.syncs.filter { $0.token == account.user.accessToken }.isEmpty)
            #expect(deviceRequests.isEmpty)
            #expect(notice.add.presenter == "agent")
        }
    }

    /// PN-S42. The account store on a full disk (its directory moved to a small disk image that is then filled): the
    /// account reports `storageUnavailable`, and once space is freed the messages sent meanwhile are posted once each.
    /// Then `agent.sqlite` is damaged while no host runs, one case each: `torn` (bytes flipped), recreated; or
    /// `rolledBack` (returned to its state before the disk-full host ran, as a log restarted over unflushed pages
    /// leaves it), opened and written again. Either way the health notice shown before the damage is not repeated (no
    /// second alerting add) and the next message is posted. The account store's corruption and integrity variants are
    /// `StoreDamageSystemTests`.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(8)), arguments: AgentFileDamage.allCases)
    func storeFailuresBecomeHealthAndLoseNothing(damage: AgentFileDamage) async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("diskfull", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            try await agent.quit()
            let copy = try damage.keep(in: scenario.root, at: scenario.folder.appending(path: "agent-file-copy", directoryHint: .isDirectory))
            let image = try DiskImage.create(in: try TestScratch.newFolder(named: "disk"))
            defer { image.detach() }
            let moved = try MovedAccount.move(account, in: scenario, to: image.mountPoint)

            // Act
            let full = try await scenario.launch(.agent)
            try await full.waitForOwning(account.key)
            _ = try image.exhaustSpace()
            var sent: [String] = []
            for index in 0..<3 {
                let text = BurstText.text("diskfull-s42", index)
                try await bob.sendText(text, to: room)
                sent.append(text)
            }
            try await full.waitForHealth("storageUnavailable", of: account.key)
            try image.releaseSpace()
            try await full.command("wake")
            let posted = try await center.waitForEvents(sent, timeout: .seconds(120))
            let notice = try await center.waitForHealthNotice("storageUnavailable")
            try await full.quit()
            try moved.restore()
            try damage.apply(in: scenario.root, rollingBackTo: copy)
            let recreated = try await scenario.launch(.agent)
            let ready = try await recreated.channel.waitForEvent(named: "ready")
            try await recreated.waitForOwning(account.key)
            try await bob.sendText("after-s42", to: room)
            try await center.waitForEvents(["after-s42"])
            let noticeAdds = try center.adds().filter { $0.request.identifier == notice.add.request.identifier }

            // Assert
            #expect(posted.values.allSatisfy { $0.identifiers.count == 1 && $0.alerting.count <= 1 })
            #expect(try ready.data.decode(String.self, at: "agentStatus") == damage.expectedOpening)
            #expect(noticeAdds.alerting.count == 1)
        }
    }

    /// PN-S59: only the agent runs; a large catch-up (360 messages in 12 rooms, more than one segment) waits for the
    /// account and a crash point after its first room segment fires in every agent instance (each relaunched at once, as
    /// launchd would): after the third death at that position the next agent
    /// stays observing, shows one `catchUpKeepsFailing` notice, and the proxy saw exactly three `/sync` requests from
    /// that position; an app (without the crash point) then syncs past it, and after it quits the agent owns again. Ten
    /// quick app launches and quits with no new events never block the agent.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(10)))
    func agentDyingOnOneCatchUpStopsAfterThreeAttemptsAndSaysSo() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let first = try await scenario.launch(.agent)
            let user = try await scenario.registerUser("dying")
            let bob = try await scenario.peer("bob")
            let carol = try await scenario.registerUser("carol")
            let rooms = try await scenario.groupRooms(12, named: "Dying", by: bob.account, members: [user, carol])
            let account = try await scenario.provision(user, through: first)
            try await first.quit()
            let night = try await NightSends.send(perRoom: 30, rooms: rooms, mentions: [:], prefix: "dying-s59", account: account, bob: bob, scenario: scenario)
            let center = CenterRecords(file: scenario.center)
            let mark = try await scenario.logMark()
            let doomedRule = CrashPointRule(name: "sync.afterSegment", index: .exactly(0), action: .terminate)

            // Act
            var deaths = 0
            for _ in 0..<3 where try await scenario.launch(.agent, crashPoints: [doomedRule]).waitForCrashPoint(timeout: .seconds(90)) {
                deaths += 1
            }
            let blocked = try await scenario.launch(.agent, crashPoints: [doomedRule])
            try await blocked.waitForState("observing", of: account.key)
            let notice = try await center.waitForHealthNotice("catchUpKeepsFailing")
            let attempts = try await scenario.syncLog(since: mark).count
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(account.key)
            try await scenario.waitForPlaced(night.events.flatMap { $0 }, account: account, through: app, timeout: .seconds(180))
            try await app.quit()
            try await blocked.command("disarm", ["name": "sync.afterSegment"])
            try await blocked.waitForOwning(account.key)
            for _ in 0..<10 {
                let quick = try await scenario.launch(.app)
                try await quick.waitForOwning(account.key)
                try await quick.quit()
            }
            try await blocked.waitForOwning(account.key, after: blocked.ownership(of: account.key).compactMap(\.generation).last)

            // Assert
            #expect(deaths == 3)
            #expect(attempts == 3)
            #expect(try center.healthNotices().filter { $0.problem == "catchUpKeepsFailing" }.alertingCount == 1)
            #expect(notice.add.presenter == "agent")
            #expect(!blocked.hasExited)
        }
    }

    /// BB-A21 (system variant): the long poll is swallowed for ten minutes of awake time, then answered with a 500, an
    /// HTML 429 and malformed JSON: the loop keeps restarting (new `/sync` requests after the swallowed one), health
    /// shows the stall, and nio's next message is posted within two polls after the faults clear.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func supervisorRestartsStalledSyncAndReportsIt() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("supervised", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            let swallow = try await scenario.proxy.addRule(SystemSync.continuation, .blackHole)
            try await agent.command("path", ["interface": "en0"])
            try await agent.command("wake")
            let mark = try await scenario.logMark()

            // Act
            try await agent.advanceAwake(by: .seconds(700))
            try await agent.waitForHealth("syncStalled", of: account.key)
            let restartsDuringStall = try await scenario.syncLog(since: mark).count
            try await scenario.proxy.removeRule(swallow)
            try await scenario.proxy.addRule(SystemSync.continuation, .replace(ReplacementResponse(status: 500, body: .json(["errcode": "M_UNKNOWN"])), forward: .never), times: 1)
            try await scenario.proxy.addRule(
                SystemSync.continuation, .replace(ReplacementResponse(status: 429, body: .text("<html>slow down</html>"), contentType: "text/html"), forward: .never), times: 1)
            try await scenario.proxy.addRule(SystemSync.continuation, .replace(ReplacementResponse(status: 200, body: .text("{not json")), forward: .never), times: 1)
            try await agent.command("wake")
            try await eventually("the three faulty answers are consumed", timeout: .seconds(120), interval: .milliseconds(200)) {
                try await scenario.syncLog(since: mark).filter { [500, 429].contains($0.status ?? 0) }.count >= 2
            }
            let cleared = try await scenario.logMark()
            try await bob.sendText("after-s21", to: room)
            try await center.waitForEvents(["after-s21"], timeout: .seconds(120))
            let pollsToMessage = try await scenario.syncLog(since: cleared).filter { $0.progress == .finished }.count

            // Assert
            #expect(restartsDuringStall >= 2)
            #expect(pollsToMessage <= 3)
            #expect(agent.healthStates(of: account.key).contains { $0.contains("syncStalled") })
        }
    }
}

/// The permission states of PN-S13.
enum PermissionCase: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The user denied it.
    case denied
    /// Never decided, user away.
    case notDetermined
    /// Authorized, but the presenter fails for an hour.
    case presenterFailure

    /// The name in test results.
    var testDescription: String {
        rawValue
    }

    /// Starts an agent owner, a room and nio.
    func prepare(_ scenario: SystemScenario) async throws -> PermissionSetup {
        let agent = try await scenario.launch(.agent)
        let account = try await scenario.signedIn("permission", through: agent)
        let bob = try await scenario.peer("bob")
        let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
        return PermissionSetup(agent: agent, account: account, bob: bob, room: room)
    }

    /// Runs the case.
    func run(_ setup: PermissionSetup, scenario: SystemScenario) async throws -> PermissionOutcome {
        let center = CenterRecords(file: scenario.center)
        let store = StoreRows(setup.account, in: scenario)
        switch self {
        case .denied:
            let earlier = try await setup.bob.sendText("earlier-s13", to: setup.room)
            try await center.waitForEvents(["earlier-s13"])
            try center.setAuthorization(.denied)
            let addsBefore = try center.adds().count
            let blocked = try await setup.bob.sendText("blocked-agent-s13", to: setup.room)
            try await scenario.waitForPlaced([blocked], account: setup.account, through: setup.agent)
            try await setup.agent.waitForHealth("notificationsNotAuthorized", of: setup.account.key)
            try await SecondSession.login(setup.account.user, in: scenario).receipt(earlier, in: setup.room)
            try await center.waitUntilGone(containing: "earlier-s13")
            try await setup.agent.advanceAwake(by: .seconds(130))
            try await eventually("the never-added row is rejected", timeout: .seconds(60), interval: .milliseconds(200)) {
                try store.presentedStates().values.contains(5)
            }
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(setup.account.key)
            let appBlocked = try await setup.bob.sendText("blocked-app-s13", to: setup.room)
            try await scenario.waitForPlaced([appBlocked], account: setup.account, through: app)
            try await app.waitForHealth("notificationsNotAuthorized", of: setup.account.key)
            let addsWhileBlocked = try center.adds().count - addsBefore
            try center.setAuthorization(.authorized)
            try await setup.bob.sendText("granted-s13", to: setup.room)
            try await center.waitForEvents(["granted-s13"])
            return PermissionOutcome(
                addsWhileBlocked: addsWhileBlocked, problemReported: true,
                staleAddsAfterGrant: try center.eventAdds(containing: "blocked-agent-s13").count + center.eventAdds(containing: "blocked-app-s13").count,
                postedAfterGrant: true, caseCheck: true)
        case .notDetermined:
            try await setup.agent.command("idle", ["seconds": 400])
            try center.setAuthorization(.notDetermined)
            let requestsBefore = try center.state().requests
            let addsBefore = try center.adds().count
            var events: [EventId] = []
            for index in 0..<200 {
                events.append(try await scenario.sendDirect("m.room.message", ["msgtype": "m.text", "body": .string(BurstText.text("pending-s13", index))], to: setup.room, as: setup.bob.account))
            }
            try await scenario.waitForPlaced(events, account: setup.account, through: setup.agent, timeout: .seconds(180))
            try await setup.agent.waitForHealth("notificationsNotAuthorized", of: setup.account.key)
            let agentRequests = try center.state().requests - requestsBefore
            try await setup.agent.advanceAwake(by: .seconds(172_800), step: .seconds(3_600))
            let addsWhileBlocked = try center.adds().count - addsBefore
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(setup.account.key)
            let appAsked = try await eventuallyFinds("the app asks for permission", timeout: .seconds(30), interval: .milliseconds(200)) {
                try center.journal().contains { $0 == .request(presenter: "app") } ? true : nil
            }
            try center.setAuthorization(.authorized)
            try await setup.bob.sendText("granted-s13", to: setup.room)
            let granted = try await center.waitForEvents(["granted-s13"])
            let stale = try center.eventAdds(byText: (0..<200).map { BurstText.text("pending-s13", $0) }).count
            return PermissionOutcome(
                addsWhileBlocked: addsWhileBlocked, problemReported: true, staleAddsAfterGrant: stale, postedAfterGrant: true,
                caseCheck: agentRequests == 0 && appAsked && granted["granted-s13"]?.first?.request.sound != NotificationSound.none)
        case .presenterFailure:
            try await setup.agent.command("presenterFailure", ["adds": "unavailable"])
            let failing = try await setup.bob.sendText("failing-s13", to: setup.room)
            try await scenario.waitForPlaced([failing], account: setup.account, through: setup.agent)
            try await setup.agent.advanceAwake(by: .seconds(3_600), step: .seconds(300))
            let addsWhileBlocked = try center.eventAdds(containing: "failing-s13").count
            try await setup.agent.command("presenterFailure", ["adds": "none"])
            let recovered = try await center.waitForEvents(["failing-s13"], timeout: .seconds(400))
            try await setup.bob.sendText("granted-s13", to: setup.room)
            try await center.waitForEvents(["granted-s13"])
            let first = recovered["failing-s13"]?.first
            return PermissionOutcome(
                addsWhileBlocked: addsWhileBlocked, problemReported: true, staleAddsAfterGrant: 0, postedAfterGrant: true,
                caseCheck: first?.request.sound == NotificationSound.none && first?.request.interruption == .passive)
        }
    }
}

/// The hosts of a PN-S13 case.
struct PermissionSetup: Sendable {
    /// The agent owner.
    let agent: SystemHost
    /// The account.
    let account: SystemAccount
    /// The sender.
    let bob: NioPeer
    /// The room.
    let room: RoomId
}

/// What a PN-S13 case observed.
struct PermissionOutcome: Sendable {
    /// Adds made while posting was not allowed.
    let addsWhileBlocked: Int
    /// The problem was reported.
    let problemReported: Bool
    /// Adds for messages decided while blocked, after the grant.
    let staleAddsAfterGrant: Int
    /// A new message posted after the grant.
    let postedAfterGrant: Bool
    /// The case's own check.
    let caseCheck: Bool
}

/// A computed request held at its first byte (PN-S14's second part).
enum ComputedRequestHold {
    /// Signs a fresh account in through `host` while its first sync's first byte is held for six minutes on the virtual
    /// proxy clock and the host's clock moves the same six minutes; returns what the host reported meanwhile.
    static func run(_ scenario: SystemScenario, through host: SystemHost) async throws -> ComputedHoldOutcome {
        let center = CenterRecords(file: scenario.center)
        let noticesBefore = try center.healthNotices().count
        let hold = try await scenario.proxy.addRule(ProxyMatch(path: "^/_matrix/client/v3/sync$", since: .absent), .delay(.seconds(360), at: .firstByte))
        let user = try await scenario.registerUser("computed")
        let account = try await host.provision(user, homeserver: scenario.homeserver)
        try await host.waitForOwning(account.key)
        try await host.advanceAwake(by: .seconds(360), step: .seconds(20))
        let reported = host.healthStates(of: account.key).contains { $0.contains("serverPreparing") }
        let notices = try center.healthNotices().count - noticesBefore
        try await scenario.proxy.removeRule(hold)
        try await scenario.proxy.advanceClock(by: .seconds(360))
        return ComputedHoldOutcome(reportedServerPreparing: reported, noticesDuringHold: notices)
    }
}

/// What the computed request's hold showed.
struct ComputedHoldOutcome: Sendable {
    /// The account reported `catchingUp(serverPreparing)`.
    let reportedServerPreparing: Bool
    /// Health notices added during the hold.
    let noticesDuringHold: Int
}

/// An account directory moved onto another volume and linked back by a symbolic link, while no host runs (PN-S42).
struct MovedAccount: Sendable {
    /// The original place.
    let original: URL
    /// The place on the other volume.
    let moved: URL

    /// Moves `account`'s directory to `volume` and links it back.
    static func move(_ account: SystemAccount, in scenario: SystemScenario, to volume: URL) throws -> MovedAccount {
        let original = scenario.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)
        let moved = volume.appending(path: account.key.rawValue, directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: original, to: moved)
        try FileManager.default.removeItem(at: original)
        try FileManager.default.createSymbolicLink(at: original, withDestinationURL: moved)
        return MovedAccount(original: original, moved: moved)
    }

    /// Moves the directory back in place of the link.
    func restore() throws {
        try FileManager.default.removeItem(at: original)
        try FileManager.default.copyItem(at: moved, to: original)
    }
}

extension Array where Element == HealthNoticeAdd {
    /// The notices among these adds that alerted.
    var alertingCount: Int {
        filter(\.add.alerts).count
    }
}
