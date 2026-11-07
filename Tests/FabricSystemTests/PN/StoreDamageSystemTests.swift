import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestServer
import Foundation
import Testing

/// PN-S42's account-store variants (PN 1.10; backbone 5.2, 5.4; C13, C15) on the in-process `HostRig`: a damaged or
/// restored account store becomes delivery health in the members that meet it, is never rewritten or deleted, and
/// costs no notification and repeats none. Bob is an in-process peer of the rig's server, and every read of the shared
/// center or of the files follows a settle.
@Suite(.scratchDirectory)
struct StoreDamageSystemTests {
    /// PN-S42, corruption: bytes of the closed account store and its log are flipped while no member runs. The next
    /// agent reports `storageUnavailable(corrupt)` with one alerting health notice and leaves the damaged files
    /// byte-identical while bob sends three messages. Once the bytes are flipped back (the repair), the next agent posts
    /// each of the three messages once, alerting at most once each, the message posted before the damage is not posted
    /// again (one notification that alerted once), and the notice never alerts a second time.
    @Test func corruptAccountStoreBecomesHealthAndLosesNothing() async throws {
        try await HostRig.with(named: "s42-corrupt") { rig in
            // Arrange
            let catchUp = try await CatchUpRig.make(in: rig, role: .agent)
            let room = try await catchUp.pairRooms(1)[0]
            try await catchUp.bob.send(text: "before-corrupt-s42", in: room)
            try await catchUp.settlePresented()
            try await catchUp.owner.quit()
            let store = RigFiles.directory(of: catchUp.account.key, in: rig)
            let names = ["store.sqlite", "store.sqlite-wal"]
            try StoreFiles.flip(names, in: store)
            let damaged = try RootFiles.digests(of: names, in: store)

            // Act
            let corrupt = try await rig.launch(.agent)
            try await catchUp.settlePresented()
            let health = RigHealth.states(of: catchUp.account.key, from: corrupt)
            let notices = try rig.center.healthNotices()
            var sent: [String] = []
            for index in 0..<3 {
                let text = BurstText.text("corrupt-s42", index)
                try await catchUp.bob.send(text: text, in: room)
                sent.append(text)
            }
            try await catchUp.settlePresented()
            try await corrupt.quit()
            let untouched = try RootFiles.digests(of: names, in: store)
            try StoreFiles.flip(names, in: store)
            let repaired = try await rig.launch(.agent)
            _ = try await repaired.waitForOwning(catchUp.account.key)
            try await catchUp.settlePresented()
            let posted = try rig.center.eventAdds(byText: sent)
            let notice = try #require(notices.first)
            let noticeAdds = try rig.center.adds().withIdentifier(notice.add.request.identifier)
            let earlier = try rig.center.eventAdds(containing: "before-corrupt-s42")

            // Assert
            #expect(RigHealth.anyContains(health, "corrupt"))
            #expect(notices.count == 1)
            #expect(notice.problem.hasPrefix("storageUnavailable"))
            #expect(!damaged.isEmpty)
            #expect(untouched == damaged)
            #expect(posted.count == 3)
            #expect(RigReadingsOfPosts.eachOnceAlertingAtMostOnce(posted))
            #expect(earlier.identifiers.count == 1)
            #expect(earlier.alerting.count == 1)
            #expect(noticeAdds.alerting.count == 1)
        }
    }
}

extension [CenterAdd] {
    /// The adds of `identifier`, in order.
    func withIdentifier(_ identifier: NotificationIdentifier) -> [CenterAdd] {
        var found: [CenterAdd] = []
        for add in self where add.request.identifier == identifier {
            found.append(add)
        }
        return found
    }
}

extension RigHealth {
    /// Whether any of `states` contains `fragment`.
    static func anyContains(_ states: [String], _ fragment: String) -> Bool {
        for state in states where state.contains(fragment) {
            return true
        }
        return false
    }
}

/// Readings of posted messages by their texts.
enum RigReadingsOfPosts {
    /// Whether every text's adds hold one identifier and alert at most once.
    static func eachOnceAlertingAtMostOnce(_ posted: [String: [CenterAdd]]) -> Bool {
        for adds in posted.values where adds.identifiers.count != 1 || adds.alerting.count > 1 {
            return false
        }
        return true
    }
}
