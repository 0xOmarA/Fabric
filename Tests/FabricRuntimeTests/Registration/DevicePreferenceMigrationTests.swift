import FabricAccount
import FabricCore
@testable import FabricRuntime
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Testing

/// `device_preference`'s step from version 1 to 2 (agent access 2.3, CR-W12-52): a registry created before agent access
/// gains `agent_access_preference` when this build opens it, reads the default `on`, takes a write, and keeps what
/// version 1 held.
@Suite(.scratchDirectory)
struct DevicePreferenceMigrationTests {
    /// A version 1 registry holding background delivery `off` opens through `DevicePreferences`: the agent access
    /// preference reads `on` (no row), a write of `off` reads back, and the background-delivery row is unchanged.
    @Test func versionOneRegistryGainsTheAgentAccessPreference() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "registry-v1"))
        let old = try await SharedDatabase.open(
            paths.registry, kind: .registry, modules: try SchemaModuleSet([RegistryModule.self, AccountLockModule.self, DevicePreferenceVersionOne.self]),
            profile: .host
        ).database
        try await old.write { txn throws(StoreFailure) in try txn.execute(PreferenceStatement.upsert, BackgroundDeliveryPreference.off.rawValue) }

        // Act
        let preferences = try await DevicePreferences.open(paths, profile: .host, signals: RecordedSignals())
        let before = try await preferences.agentAccess()
        try await preferences.setAgentAccess(.off)
        let after = try await preferences.agentAccess()
        let delivery = try await preferences.backgroundDelivery()

        // Assert
        #expect(before == .known(.on))
        #expect(after == .known(.off))
        #expect(delivery == .known(.off))
    }
}

/// `device_preference` as version 1 created it, before agent access.
private enum DevicePreferenceVersionOne: SchemaModule {
    /// `device_preference`.
    static let id = SchemaModuleID.devicePreference
    /// Version 1.
    static let currentVersion = SchemaVersion.first
    /// Every build.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build.
    static let minWriterBuild = BuildFloor.anyBuild
    /// Version 1's tables.
    static let creation = DevicePreferenceModule.versionOne
    /// None.
    static let steps: [MigrationStep] = []
}
