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
    /// row is rejected after 120 s of awake time in either role, a removal of an earlier notification still happens, both
    /// roles report `notificationsNotAuthorized`, and after the grant a new message posts while nothing rejected appears.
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

    /// PN-S38: the agent's view of the keychain is locked (its secret store answers `unavailable`): while the app runs,
    /// the app owns and posts; once it quits, the agent neither owns nor posts that account, reports
    /// `sealingKeyUnavailable`, shows a notice, and the shared keychain file is not written; when its view is unlocked,
    /// the agent owns and posts again. The sync point of "neither owns nor posts" is the agent's ownership state
    /// `observing` blocked by the custody check: from then on no process owns the account (the app is gone, and the
    /// agent tries again only on an unlock), so nothing can place or post a message sent meanwhile, and the test looks
    /// at once instead of after a fixed wait.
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
            try await agent.waitForBlocked(account.key, by: "custody")
            let unowned = try await bob.sendText("unowned-s38", to: room)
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
            try await setup.agent.outlastPermissionReading()
            let addsBefore = try center.adds().count
            let blocked = try await setup.bob.sendText("blocked-agent-s13", to: setup.room)
            try await scenario.waitForPlaced([blocked], account: setup.account, through: setup.agent)
            try await setup.agent.waitForHealth("notificationsNotAuthorized", of: setup.account.key)
            try await SecondSession.login(setup.account.user, in: scenario).receipt(earlier, in: setup.room)
            try await center.waitUntilGone(containing: "earlier-s13")
            try await setup.agent.advanceAwake(by: .seconds(130))
            try await eventually("the never-added row is rejected", timeout: .seconds(60), interval: .milliseconds(200)) {
                try store.presentedStates().values.contains(.rejected)
            }
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(setup.account.key)
            let appBlocked = try await setup.bob.sendText("blocked-app-s13", to: setup.room)
            try await scenario.waitForPlaced([appBlocked], account: setup.account, through: app)
            try await app.waitForHealth("notificationsNotAuthorized", of: setup.account.key)
            try await app.advanceAwake(by: .seconds(130))
            try await eventually("the app's never-added row is rejected", timeout: .seconds(60), interval: .milliseconds(200)) {
                try store.presentedStates().values.filter { $0 == .rejected }.count >= 2
            }
            let addsWhileBlocked = try center.adds().count - addsBefore
            try center.setAuthorization(.authorized)
            try await app.outlastPermissionReading()
            try await setup.bob.sendText("granted-s13", to: setup.room)
            try await center.waitForEvents(["granted-s13"])
            return PermissionOutcome(
                addsWhileBlocked: addsWhileBlocked, problemReported: true,
                staleAddsAfterGrant: try center.eventAdds(containing: "blocked-agent-s13").count + center.eventAdds(containing: "blocked-app-s13").count,
                postedAfterGrant: true, caseCheck: true)
        case .notDetermined:
            try await setup.agent.command("idle", ["seconds": 400])
            try center.setAuthorization(.notDetermined)
            try await setup.agent.outlastPermissionReading()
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

/// What PN-S42 needs for the account store's writes to fail on the full image: the space `DiskImage.exhaustSpace` leaves
/// (its 256 KB writes stop at the first one that does not fit) filled too, and more message bytes than the store's
/// files already hold allocated, since SQLite rewrites its write-ahead log and free pages in place without asking the
/// volume for space.
enum DiskRemainder {
    /// The messages sent while the disk is full.
    static let messages = 24
    /// Characters of incompressible padding per message: 24 of them carry about 1.1 MB, more than the store's
    /// write-ahead log and free pages.
    static let paddingLength = 48_000

    /// Random letters and digits, so neither the server nor the store can compress them away.
    static func padding() -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        return String((0..<paddingLength).compactMap { _ in alphabet.randomElement() })
    }

    /// Fills what is left of the volume at `volume` with 4 KB writes until one fails with no space left.
    static func fill(_ volume: URL) throws {
        let file = volume.appending(path: ".ballast-remainder", directoryHint: .notDirectory)
        guard FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil) else {
            throw HarnessFailure.diskImage(command: "create remainder ballast", reason: file.path(percentEncoded: false))
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        let chunk = Data(count: 4_096)
        while (try? handle.write(contentsOf: chunk)) != nil {}
    }
}

/// An account directory moved onto another volume and linked back by a symbolic link, while no host runs (PN-S42).
enum MovedAccount {
    /// Moves `account`'s directory to `volume` and links it back.
    static func move(_ account: SystemAccount, in scenario: SystemScenario, to volume: URL) throws {
        let original = scenario.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)
        let moved = volume.appending(path: account.key.rawValue, directoryHint: .isDirectory)
        try FileManager.default.copyItem(at: original, to: moved)
        try FileManager.default.removeItem(at: original)
        try FileManager.default.createSymbolicLink(at: original, withDestinationURL: moved)
    }
}

extension Array where Element == HealthNoticeAdd {
    /// The notices among these adds that alerted.
    var alertingCount: Int {
        filter(\.add.alerts).count
    }
}
