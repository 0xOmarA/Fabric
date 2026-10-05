import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// Durability per file kind (backbone 2.4, F3, F4; DC 2.1).
@Suite(.scratchDirectory)
struct DurabilityTests {
    /// Store probe, a weaker oracle: it reads back what each writer connection is configured to do, which no
    /// counterpart can observe on a commit. `checkpoint_fullfsync=1` and `wal_autocheckpoint=0` (commits never
    /// checkpoint, DC 2.1) on every kind; `FULL`/`1` on the power-safe ones and `NORMAL`/`0` on the crash-safe
    /// ones.
    @Test func durabilityPragmasMatchFileKind() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer()
        let modules = try SchemaModuleSet([NoteModule.self])
        let inbox = try await InboxWriter.open(fixture.store.paths, profile: .host, sealing: fixture.keys, modules: .inbox)
        let shared: [StoreFileKind: URL] = [
            .registry: fixture.root.registry, .agentStatus: fixture.root.agentStore, .uiState: fixture.root.uiStore,
        ]

        // Act
        var reports: [StoreFileKind: DurabilityReport] = [
            .accountStore: try await writer.durabilityReport(), .inbox: try await inbox.database.durabilityReport(),
        ]
        for (kind, url) in shared {
            let database = try await SharedDatabase.open(url, kind: kind, modules: modules, profile: .host).database
            reports[kind] = try await database.durabilityReport()
        }

        // Assert
        for kind in StoreFileKind.allCases {
            #expect(reports[kind] == DurabilityReport.expected(for: kind.durability))
            #expect(reports[kind]?.checkpointFullfsync == .enabled)
            #expect(reports[kind]?.autoCheckpoint == .off)
            #expect(reports[kind]?.journalMode == .wal)
        }
        #expect([StoreFileKind.accountStore, .inbox, .registry].map { reports[$0]?.synchronous } == [.full, .full, .full])
        #expect([StoreFileKind.accountStore, .inbox, .registry].map { reports[$0]?.fullfsync } == [.enabled, .enabled, .enabled])
        #expect([StoreFileKind.agentStatus, .uiState].map { reports[$0]?.synchronous } == [.normal, .normal])
        #expect([StoreFileKind.agentStatus, .uiState].map { reports[$0]?.fullfsync } == [.disabled, .disabled])
    }

    /// Every store file kind has its fixed durability, corruption policy and schema evolution: the account store, inbox
    /// and registry are power-safe and salvaged read-only, agent status and UI state are crash-safe and recreated, and
    /// only the account store is migrated by its owner (backbone 2.4, 3.8).
    @Test func fileKindsCarryTheirFixedPolicies() {
        // Arrange
        let kinds = StoreFileKind.allCases

        // Act
        let policies = kinds.map { "\($0):\($0.durability):\($0.corruptionPolicy):\($0.evolution)" }

        // Assert
        #expect(
            policies == [
                "accountStore:powerSafe:salvageReadOnly:ownerMigrated", "inbox:powerSafe:salvageReadOnly:additive",
                "registry:powerSafe:salvageReadOnly:additive", "agentStatus:crashSafe:recreate:additive",
                "uiState:crashSafe:recreate:additive",
            ])
    }
}
