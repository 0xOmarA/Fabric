import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import Testing

/// PN 1.2.4's standing rule with agent access 2.3's column: the stamp's path decides first (never the build), then
/// background delivery with the account set, then agent access; only "not wanted" by both preferences unregisters.
/// Both preferences default to `on` and survive a reopen.
@Suite(.scratchDirectory)
struct AgentStandingTests {
    /// Every row of the rule's table with agent access off: today's rows, unchanged.
    @Test func standingFollowsThePathThenThePreferenceThenTheAccounts() {
        // Arrange
        let own = BundlePath(stored: "/Applications/Fabric.app")
        let other = BundlePath(stored: "/Volumes/Copy/Fabric.app")
        let ownStamp = StampReading.present(RegistrationStamp(build: BuildStamp(bytes: [1]), path: own))
        let newerBuildStamp = StampReading.present(RegistrationStamp(build: BuildStamp(bytes: [2]), path: own))
        let otherStamp = StampReading.present(RegistrationStamp(build: BuildStamp(bytes: [1]), path: other))

        // Act
        let outcomes = [
            AgentStanding.evaluate(delivery: .known(.on), access: .known(.off), accounts: .some, stamp: .absent, own: own),
            AgentStanding.evaluate(delivery: .known(.off), access: .known(.off), accounts: .none, stamp: otherStamp, own: own),
            AgentStanding.evaluate(delivery: .known(.off), access: .known(.off), accounts: .some, stamp: ownStamp, own: own),
            AgentStanding.evaluate(delivery: .unrecognized(9), access: .known(.off), accounts: .some, stamp: ownStamp, own: own),
            AgentStanding.evaluate(delivery: .known(.on), access: .known(.off), accounts: .none, stamp: ownStamp, own: own),
            AgentStanding.evaluate(delivery: .known(.on), access: .known(.off), accounts: .some, stamp: ownStamp, own: own),
            AgentStanding.evaluate(delivery: .known(.on), access: .known(.off), accounts: .some, stamp: newerBuildStamp, own: own),
        ]

        // Assert
        #expect(
            outcomes == [
                .dormant(.notTheRegisteredCopy), .dormant(.notTheRegisteredCopy), .dormant(.userTurnedOff), .dormant(.userTurnedOff),
                .dormant(.noAccounts), .wanted, .wanted,
            ])
        #expect([AgentDormancy.userTurnedOff, .noAccounts, .notTheRegisteredCopy].map(AgentStanding.unregisters) == [.unregister, .unregister, .idle])
    }

    /// Every serving row of agent access 2.3's table with agent access on: no account serves `noAccounts` whatever
    /// delivery says, delivery off (or a code this build does not know) with accounts serves on demand, delivery on with
    /// accounts is `wanted` as before, another copy's stamp still idles, and an unknown agent access code reads as off.
    @Test func agentAccessOnServesWhereDeliveryAloneWouldBeDormant() {
        // Arrange
        let own = BundlePath(stored: "/Applications/Fabric.app")
        let ownStamp = StampReading.present(RegistrationStamp(build: BuildStamp(bytes: [1]), path: own))
        let otherStamp = StampReading.present(RegistrationStamp(build: BuildStamp(bytes: [1]), path: BundlePath(stored: "/Volumes/Copy/Fabric.app")))

        // Act
        let outcomes = [
            AgentStanding.evaluate(delivery: .known(.on), access: .known(.on), accounts: .none, stamp: ownStamp, own: own),
            AgentStanding.evaluate(delivery: .known(.off), access: .known(.on), accounts: .none, stamp: ownStamp, own: own),
            AgentStanding.evaluate(delivery: .known(.off), access: .known(.on), accounts: .some, stamp: ownStamp, own: own),
            AgentStanding.evaluate(delivery: .unrecognized(9), access: .known(.on), accounts: .some, stamp: ownStamp, own: own),
            AgentStanding.evaluate(delivery: .known(.on), access: .known(.on), accounts: .some, stamp: ownStamp, own: own),
            AgentStanding.evaluate(delivery: .known(.off), access: .known(.on), accounts: .some, stamp: otherStamp, own: own),
            AgentStanding.evaluate(delivery: .known(.off), access: .unrecognized(7), accounts: .some, stamp: ownStamp, own: own),
        ]

        // Assert
        #expect(
            outcomes == [
                .serving(.noAccounts), .serving(.noAccounts), .serving(.onDemand), .serving(.onDemand), .wanted, .dormant(.notTheRegisteredCopy),
                .dormant(.userTurnedOff),
            ])
    }

    /// With no row both preferences read `on`; written values and the stamp read back after the registry is reopened.
    @Test func preferenceDefaultsToOnAndWrittenValuesSurviveAReopen() async throws {
        // Arrange
        let rig = try await RegistrationRig.make(agentAccess: .unwritten)
        let initial = try await rig.preferences.backgroundDelivery()
        let initialAccess = try await rig.preferences.agentAccess()
        let stamp = RegistrationStamp(build: BuildStamp(bytes: [4, 2]), path: RegistrationRig.path)

        // Act
        try await rig.preferences.setBackgroundDelivery(.off)
        try await rig.preferences.setAgentAccess(.off)
        try await rig.preferences.writeStamp(stamp)
        let reopened = try await DevicePreferences.open(rig.paths, profile: .host, signals: rig.signals)

        // Assert
        #expect(initial == .known(.on))
        #expect(initialAccess == .known(.on))
        #expect(try await reopened.backgroundDelivery() == .known(.off))
        #expect(try await reopened.agentAccess() == .known(.off))
        #expect(try await reopened.stamp() == .present(stamp))
    }
}
