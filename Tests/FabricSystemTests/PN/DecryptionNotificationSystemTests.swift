import FabricCore
import FabricJSON
import FabricNotify
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Late keys, placeholders and decryption across owners (PN 1.7.6; PN-S37; C4): nio holds a message's room key back
/// from Fabric's device and releases it later. PN-S53's night jumped a system-clock host's clocks, which `FabricHost`
/// no longer does; S-PORT-PN replaces it on manual clocks (scripts/test-verdicts.txt).
@Suite(.serialized, .scratchDirectory)
struct DecryptionNotificationSystemTests {

    /// PN-S37: the agent decrypts nio's first DM (an Olm session from nio's device now exists in the store); an app
    /// launches and owns; nio rotates its Megolm session, so the next DM's key comes over that Olm session, which the
    /// app decrypts from the agent's committed state without restarting: the DM is posted with its text by the app.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(5)))
    func newOwnerDecryptsAndNotifiesWithoutRestart() async throws {
        try await SystemScenario.with { scenario in
            // Arrange
            let agent = try await scenario.launch(.agent)
            let account = try await scenario.signedIn("olmowner", through: agent)
            let bob = try await scenario.peer("bob")
            let room = try await scenario.sharedRoom(account, with: bob, encryption: .encrypted)
            let center = CenterRecords(file: scenario.center)
            try await bob.sendText("first-s37", to: room)
            try await center.waitForEvents(["first-s37"])
            let app = try await scenario.launch(.app)
            try await app.waitForOwning(account.key)

            // Act
            _ = try await bob.peer.send("ext_ei_rotate", ["room": .string(room.rawValue)])
            let next = try await bob.sendText("next-s37", to: room)
            let posted = try await center.waitForEvents(["next-s37"])
            let states = try await app.eventStates([next], account: account.key)

            // Assert
            #expect(posted["next-s37"]?.first?.presenter == "app")
            #expect(posted["next-s37"]?.first?.request.category == .message)
            #expect(states.first?.body == "next-s37")
            #expect(!app.hasExited)
        }
    }
}

/// The silent updates that follow a placeholder or summary once its keys arrive (PN 1.7.6).
enum DecryptedUpdates {
    /// The adds of `shown`'s identifier after it, once one carries a DM's text (a placeholder), or at once for a
    /// summary, whose count does not change.
    static func wait(after shown: CenterAdd, in center: CenterRecords) async throws -> [CenterAdd] {
        guard shown.kind == .event else {
            return []
        }
        return try await eventuallyFinds("the placeholder is updated with its text", timeout: .seconds(60), interval: .milliseconds(200)) {
            let adds = try center.adds().filter { $0.request.identifier == shown.request.identifier }
            return adds.contains { $0.text.contains("-s53") } ? Array(adds.dropFirst()) : nil
        }
    }
}
