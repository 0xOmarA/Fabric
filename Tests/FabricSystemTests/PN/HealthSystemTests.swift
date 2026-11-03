import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Delivery health and "notifications paused" (PN 1.8.1, 1.10; PN-S38, PN-S39, PN-S59; C2, C16, C52): problems
/// become visible exactly once, lose nothing, and clear on recovery. PN-S13 jumped system-clock hosts' clocks, which
/// `FabricHost` no longer does; S-PORT-PN replaces it on manual clocks (scripts/test-verdicts.txt).
@Suite(.serialized, .scratchDirectory)
struct HealthSystemTests {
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
    /// that position; an app (without the crash point) then syncs past it, and after it quits the agent owns again (its
    /// crash point disarmed while the app still owns, so the catch-up it starts on acquiring never reaches it, whatever
    /// moment the app's release wakes it). Ten quick app launches and quits with no new events never block the agent.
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
            try await blocked.command("disarm", ["name": "sync.afterSegment"])
            try await app.quit()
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

extension Array where Element == HealthNoticeAdd {
    /// The notices among these adds that alerted.
    var alertingCount: Int {
        filter(\.add.alerts).count
    }
}
