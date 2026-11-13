import FabricAppRole
import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// "Share my time zone" on two Macs of one person in different zones, against tuwunel and Synapse (owner decision 7 as
/// the lead settled it on 2026-11-13): the profile holds the zone of the Mac the person last changed zone on, or last
/// turned sharing on with. A Mac writes `m.tz` only when sharing is turned on there or its own zone changes while sharing
/// is on; never at sign-in or when Settings shows a zone that differs, and never because the other Mac renamed the
/// person. The oracles are the server's profile and the requests each app's listener saw.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SharedTimeZoneTwoMacsCapabilityTests {
    /// Alice shares her zone on her Mac in Tokyo. Her Mac in Berlin signs in, shows sharing on with Tokyo and writes
    /// nothing; she renames herself on each Mac in turn and the other Mac follows the rename without writing its own zone.
    /// When the Berlin Mac moves to Paris it writes Paris, and the Tokyo Mac, renamed again, leaves Paris in place.
    @Test(arguments: HomeserverKind.allCases) func eachMacWritesItsZoneOnlyWhenItsOwnZoneChangesOrSharingIsTurnedOn(
        on server: HomeserverKind
    ) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
            let berlin = try #require(TimeZone(identifier: "Europe/Berlin"))
            let paris = try #require(TimeZone(identifier: "Europe/Paris"))
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let tokyoMac = try CapabilityMac(zone: tokyo)
            let first = try await scenario.launchApp(on: tokyoMac)
            _ = try await first.signIn(alice)
            try await first.open(room)
            let firstForm = try await first.openAccountInformation()
            try await first.settle("Share my time zone offered on the Tokyo Mac") { firstForm.facts.shareTimeZone == false }
            await first.perform(.shareTimeZone(true), on: firstForm)
            let served = scenario.server
            try await first.settle("Tokyo shared", untilAsync: { (try? await served.profileField("m.tz", of: alice.userID, as: alice)) == tokyo.identifier })
            let berlinMac = try CapabilityMac(zone: berlin)
            let second = try await scenario.launchApp(on: berlinMac)
            let secondMark = try await second.listener.logMark()
            _ = try await second.signIn(alice)
            try await second.open(room)
            let secondForm = try await second.openAccountInformation()
            try await second.settle("sharing on, as the profile holds, on the Berlin Mac") { secondForm.facts.shareTimeZone == true }

            // Act
            await first.perform(.setName("Alice in Tokyo"), on: firstForm)
            try await second.settle("the Berlin Mac follows the rename made in Tokyo") { secondForm.facts.displayName == "Alice in Tokyo" }
            let afterTokyoRename = try await served.profileField("m.tz", of: alice.userID, as: alice)
            await second.perform(.setName("Alice in Berlin"), on: secondForm)
            try await first.settle("the Tokyo Mac follows the rename made in Berlin") { firstForm.facts.displayName == "Alice in Berlin" }
            let afterBerlinRename = try await served.profileField("m.tz", of: alice.userID, as: alice)
            let berlinWrites = try await Self.zoneWrites(second, since: secondMark)
            let firstMark = try await first.listener.logMark()
            berlinMac.zone.move(to: paris)
            try await second.settle("Paris written after the Berlin Mac moved", untilAsync: {
                (try? await served.profileField("m.tz", of: alice.userID, as: alice)) == paris.identifier
            })
            await first.perform(.setName("Alice back in Tokyo"), on: firstForm)
            try await second.settle("the Paris Mac follows the second rename made in Tokyo") { secondForm.facts.displayName == "Alice back in Tokyo" }
            let afterSecondTokyoRename = try await served.profileField("m.tz", of: alice.userID, as: alice)
            let tokyoWrites = try await Self.zoneWrites(first, since: firstMark)

            // Assert
            #expect(afterTokyoRename == tokyo.identifier)
            #expect(afterBerlinRename == tokyo.identifier)
            #expect(berlinWrites == 0)
            #expect(afterSecondTokyoRename == paris.identifier)
            #expect(tokyoWrites == 0)
        }
    }

    /// The writes of `m.tz` (`PUT /profile/{userId}/m.tz`) the app's listener saw since `mark`.
    static func zoneWrites(_ app: CapabilityApp, since mark: Int) async throws -> Int {
        try await app.listener.log(since: mark).filter { $0.method == "PUT" && $0.path.hasSuffix("/m.tz") }.count
    }
}
