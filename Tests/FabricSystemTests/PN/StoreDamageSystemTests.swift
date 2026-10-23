import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// PN-S42's account-store variants (PN 1.10; backbone 5.2, 5.4; C13, C15): a damaged or restored account store
/// becomes delivery health in the processes that meet it, is never rewritten or deleted, and costs no notification and
/// repeats none.
@Suite(.serialized, .scratchDirectory)
struct StoreDamageSystemTests {
    /// PN-S42, corruption: bytes of the closed account store and its log are flipped while no host runs. The next agent
    /// reports `storageUnavailable(corrupt)` with one alerting health notice and leaves the damaged files byte-identical
    /// while nio sends three messages. Once the bytes are flipped back (the repair), the next agent posts each of the
    /// three messages once, the message posted before the damage is not posted again (one notification that alerts
    /// once; a silent update of it, such as the sender's display name a lazy server sends later, PN 1.7.8, posts
    /// nothing new), and the notice never alerts a second time.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func corruptAccountStoreBecomesHealthAndLosesNothing() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("corrupt", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .plain)
            let center = CenterRecords(file: scenario.center)
            try await bob.sendText("before-corrupt-s42", to: room)
            try await center.waitForEvents(["before-corrupt-s42"])
            try await agent.quit()
            let store = scenario.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)
            let names = ["store.sqlite", "store.sqlite-wal"]
            try StoreFiles.flip(names, in: store)
            let damaged = try RootFiles.digests(of: names, in: store)

            // Act
            let corrupt = try await scenario.launch(.agent)
            try await corrupt.waitForHealth("corrupt", of: account.key)
            let notice = try await center.waitForHealthNotice("storageUnavailable")
            var sent: [String] = []
            for index in 0..<3 {
                let text = BurstText.text("corrupt-s42", index)
                try await bob.sendText(text, to: room)
                sent.append(text)
            }
            try await corrupt.quit()
            let untouched = try RootFiles.digests(of: names, in: store)
            try StoreFiles.flip(names, in: store)
            let repaired = try await scenario.launch(.agent)
            try await repaired.waitForOwning(account.key)
            let posted = try await center.waitForEvents(sent, timeout: .seconds(120))
            let noticeAdds = try center.adds().filter { $0.request.identifier == notice.add.request.identifier }
            let earlier = try center.eventAdds(containing: "before-corrupt-s42")

            // Assert
            #expect(!damaged.isEmpty)
            #expect(untouched == damaged)
            #expect(posted.values.allSatisfy { $0.identifiers.count == 1 && $0.alerting.count <= 1 })
            #expect(earlier.identifiers.count == 1 && earlier.alerting.count == 1, "adds of the earlier message: \(earlier.map { "\($0.request.identifier) by \($0.presenter), sound \($0.request.sound), \($0.request.content)" })")
            #expect(noticeAdds.alerting.count == 1)
        }
    }

    /// PN-S42, integrity (C13): the account directory is copied while no host runs; an agent then replenishes the
    /// one-time keys nio claimed, which advances the custody watermark mirrored into the shared keychain, and the copy
    /// is restored. The next agent retires the account and reports `storeIntegrity`, and so does an app launched after
    /// it; neither owns the account, one health notice alerts once whichever role shows it, and the message posted
    /// before the restore is not posted again: one notification, no later add of it alerts, and each later add carries
    /// new text. The agent that advances the watermark syncs from the same store, and behind a lazy server
    /// (`lazy-everywhere`) the sender's display name can reach it after the first post; it then updates that
    /// notification silently (PN 1.7.8, 1.7.10), which posts nothing new; an update whose add a quit cut off before its
    /// record is added again quietly and in place by the next owner (PN 1.8.3 step 5, CR-W7-12), which shows nothing new
    /// either, while revision 1 added again, loudly or quietly, is a second post. The oracle reads the row's revision
    /// from the store the last owner left, before the restore replaces it (CR-W13-8).
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(6)))
    func storeIntegrityProblemIsShownInBothRolesAndRepeatsNothing() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("integrity", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            let center = CenterRecords(file: scenario.center)
            try await bob.sendText("before-restore-s42", to: room)
            try await center.waitForEvents(["before-restore-s42"])
            try await agent.quit()
            let directory = scenario.root.appending(path: "accounts/\(account.key.rawValue)", directoryHint: .isDirectory)
            let snapshot = scenario.folder.appending(path: "snapshot-\(account.key.rawValue)", directoryHint: .isDirectory)
            try FileManager.default.copyItem(at: directory, to: snapshot)
            let advancing = try await scenario.launch(.agent)
            try await advancing.waitForOwning(account.key)
            let uploadsBefore = try await scenario.proxy.log().filter { $0.path == "/_matrix/client/v3/keys/upload" }.count
            for _ in 1...40 {
                try await scenario.claimOneTimeKey(of: account, as: bob.account)
            }
            try await eventually("the agent replenishes its one-time keys", timeout: .seconds(120), interval: .milliseconds(200)) {
                try await scenario.proxy.log().filter { $0.path == "/_matrix/client/v3/keys/upload" && $0.status == 200 }.count > uploadsBefore
            }
            try await advancing.quit()
            let revisions = try StoreRows(account, in: scenario).presentedRevisions()
            try FileManager.default.removeItem(at: directory)
            try FileManager.default.copyItem(at: snapshot, to: directory)

            // Act
            let restored = try await scenario.launch(.agent)
            try await restored.waitForHealth("storeIntegrity", of: account.key)
            let app = try await scenario.launch(.app)
            try await app.waitForHealth("storeIntegrity", of: account.key)
            let notice = try await center.waitForHealthNotice("storeIntegrity")
            try await app.quit()
            try await restored.quit()
            let noticeAdds = try center.adds().filter { $0.request.identifier == notice.add.request.identifier }
            let earlier = try center.eventAdds(containing: "before-restore-s42")
            let owned = (restored.ownership(of: account.key) + app.ownership(of: account.key)).filter { $0.state == "owning" }

            // Assert
            #expect(owned.isEmpty)
            #expect(noticeAdds.alerting.count == 1)
            #expect(
                earlier.presentOnceWithSilentUpdates(in: revisions),
                "adds of the earlier message: \(earlier.map { "\($0.request.identifier) at \(revisions.reach(of: $0.request.identifier)) by \($0.presenter), sound \($0.request.sound), \($0.request.interruption), \($0.request.content)" })")
        }
    }
}
