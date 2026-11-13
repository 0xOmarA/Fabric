import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A time zone another device of the person shares is a field other people see, which only an act of the person
/// changes (owner decision, 2026-11-13), through the app as it ships on tuwunel and on Synapse: Fabric shows it in
/// Settings as it is, with "Use This Mac's Time Zone", and a change of this Mac's own time zone never writes over it;
/// once the person chose this Mac's zone, the profile follows this Mac's changes again. Bob reads Alice's `m.tz` at the
/// server.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TimeZoneElsewhereCapabilityTests {
    /// Another session of Alice's shares Pacific/Auckland: reopened, Account Information shows it with the button; the
    /// Mac moving to Asia/Tokyo leaves Auckland at the server; the button writes Tokyo; the Mac moving to Europe/Berlin
    /// then writes Berlin.
    @Test(arguments: HomeserverKind.allCases)
    func zoneSetElsewhereIsShownAndNeverWrittenOver(on kind: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: kind) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            _ = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            let form = try await app.openAccountInformation()
            try await app.settle("Share my time zone offered and off") { form.facts.shareTimeZone == false }
            let server = scenario.server
            let atServer = { (try? await server.profileField("m.tz", of: alice.userID, as: bob.account)) ?? nil }

            // Act
            try await server.setProfileField("m.tz", to: "Pacific/Auckland", of: alice)
            _ = try await app.openAccountInformation()
            try await app.settle("the zone set elsewhere in Account Information") { form.facts.shareTimeZone == true && form.facts.zoneElsewhere != nil }
            let shown = form.facts.zoneElsewhere
            let heard = session.settings.statistics.timeZoneChanges
            app.mac.zone.move(to: try #require(TimeZone(identifier: "Asia/Tokyo")))
            try await app.settle("the Mac's move heard") { session.settings.statistics.timeZoneChanges == heard + 1 }
            let afterMove = await atServer()
            await app.perform(.useThisMacsTimeZone, on: form)
            try await app.settle("this Mac's zone at the server", untilAsync: { await atServer() == "Asia/Tokyo" })
            try await app.settle("the line gone") { form.facts.zoneElsewhere == nil }
            app.mac.zone.move(to: try #require(TimeZone(identifier: "Europe/Berlin")))
            try await app.settle("the Mac's next move followed", untilAsync: { await atServer() == "Europe/Berlin" })

            // Assert
            #expect(shown != nil)
            #expect(afterMove == "Pacific/Auckland")
            #expect(form.facts.shareTimeZone == true)
            #expect(form.facts.failure == nil)
        }
    }
}
