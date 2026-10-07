import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import Testing

/// PN 1.2.4's standing rule: the stamp's path decides first (never the build), then the preference, then the account
/// set; only "not wanted" unregisters. The preference defaults to `on` and survives a reopen.
@Suite(.scratchDirectory)
struct AgentStandingTests {
    /// Every row of the rule's table.
    @Test func standingFollowsThePathThenThePreferenceThenTheAccounts() {
        // Arrange
        let own = BundlePath(stored: "/Applications/Fabric.app")
        let other = BundlePath(stored: "/Volumes/Copy/Fabric.app")
        let ownStamp = StampReading.present(RegistrationStamp(build: BuildStamp(bytes: [1]), path: own))
        let newerBuildStamp = StampReading.present(RegistrationStamp(build: BuildStamp(bytes: [2]), path: own))
        let otherStamp = StampReading.present(RegistrationStamp(build: BuildStamp(bytes: [1]), path: other))

        // Act
        let outcomes = [
            AgentStanding.evaluate(preference: .known(.on), accounts: .some, stamp: .absent, own: own),
            AgentStanding.evaluate(preference: .known(.off), accounts: .none, stamp: otherStamp, own: own),
            AgentStanding.evaluate(preference: .known(.off), accounts: .some, stamp: ownStamp, own: own),
            AgentStanding.evaluate(preference: .unrecognized(9), accounts: .some, stamp: ownStamp, own: own),
            AgentStanding.evaluate(preference: .known(.on), accounts: .none, stamp: ownStamp, own: own),
            AgentStanding.evaluate(preference: .known(.on), accounts: .some, stamp: ownStamp, own: own),
            AgentStanding.evaluate(preference: .known(.on), accounts: .some, stamp: newerBuildStamp, own: own),
        ]

        // Assert
        #expect(
            outcomes == [
                .dormant(.notTheRegisteredCopy), .dormant(.notTheRegisteredCopy), .dormant(.userTurnedOff), .dormant(.userTurnedOff),
                .dormant(.noAccounts), .wanted, .wanted,
            ])
        #expect([AgentDormancy.userTurnedOff, .noAccounts, .notTheRegisteredCopy].map(AgentStanding.unregisters) == [.unregister, .unregister, .idle])
    }

    /// With no row the preference reads `on`; a written `off` and stamp read back after the registry is reopened.
    @Test func preferenceDefaultsToOnAndWrittenValuesSurviveAReopen() async throws {
        // Arrange
        let rig = try await RegistrationRig.make()
        let initial = try await rig.preferences.backgroundDelivery()
        let stamp = RegistrationStamp(build: BuildStamp(bytes: [4, 2]), path: RegistrationRig.path)

        // Act
        try await rig.preferences.setBackgroundDelivery(.off)
        try await rig.preferences.writeStamp(stamp)
        let reopened = try await DevicePreferences.open(rig.paths, profile: .host, signals: rig.signals)

        // Assert
        #expect(initial == .known(.on))
        #expect(try await reopened.backgroundDelivery() == .known(.off))
        #expect(try await reopened.stamp() == .present(stamp))
    }
}
