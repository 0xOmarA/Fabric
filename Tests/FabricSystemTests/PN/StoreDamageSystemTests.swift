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
}
