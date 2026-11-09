import FabricAccount
import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Account settings through the app as it ships (PLAN W15.2; trace row CAP-account-settings): the Status field of
/// Settings › Account Information sets the account's status message, and a status set in another client shows there,
/// against tuwunel and a nio Bob. The oracles are the presence tuwunel serves and the presence nio's client reads.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct AccountSettingsCapabilityTests {
    /// Alice types "Back at three" into the Status field and commits it: tuwunel serves it as her `status_msg`, to Bob
    /// as to nio's client. She then sets "On the train" in another client: the Status field shows that one.
    @Test func accountSettingsStatusReachesNioAndTuwunelAndFollowsAStatusSetElsewhere() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let form = try await app.openAccountInformation()
            try await app.settle("the online status read") { form.facts.showOnline != nil }

            // Act
            await app.perform(.setStatus("Back at three"), on: form)
            try await app.settle("the status in Account Information") { form.facts.status == "Back at three" }
            let atTuwunel = try await scenario.server.presence(of: alice.userID, as: bob.account)
            let atNio = try await bob.presence(of: alice.userID)
            try await scenario.server.setPresence("online", status: "On the train", of: alice)
            try await app.settle("the status set elsewhere in Account Information") { form.facts.status == "On the train" }
            let followed = form.facts.status

            // Assert
            #expect(atTuwunel.statusMessage == "Back at three")
            #expect(atNio.statusMessage == "Back at three")
            #expect(atTuwunel.presence == "online")
            #expect(followed == "On the train")
            #expect(form.facts.showOnline == true)
        }
    }
}
