import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Delivery health and "notifications paused" (PN 1.8.1, 1.10; PN-S38, PN-S39; C2, C16, C52): problems become visible
/// exactly once, lose nothing, and clear on recovery. PN-S13 jumped system-clock hosts' clocks, which `FabricHost` no
/// longer does, and PN-S59 waited on real time for a standby agent racing its crash point's disarm; S-PORT-PN replaces
/// both on manual clocks (scripts/test-verdicts.txt).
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
}
