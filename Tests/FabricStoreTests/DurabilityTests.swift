import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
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

    /// Durability as the disk sees it (backbone 2.4, F3), read from the test VFS's sync ledger rather than from the
    /// pragmas: one steady-state commit to each kind's file syncs only that file's write-ahead log, exactly once and
    /// with `SQLITE_SYNC_FULL`, on the power-safe kinds (account store, inbox, registry), and syncs nothing on the
    /// crash-safe kinds (agent status, UI state).
    @Test func eachFileKindsCommitIssuesTheSyncsItsDurabilityPromises() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "durability")
        let world = try TestStorage.world(at: root)
        let fixture = try StoreFixture(rootURL: root)
        let writer = try await fixture.writer(checkpoints: .manual)
        let inbox = try await InboxWriter.open(fixture.store.paths, profile: .host, sealing: fixture.keys, modules: .inbox)
        let modules = try SchemaModuleSet([NoteModule.self])
        var shared: [StoreFileKind: SharedDatabase] = [:]
        for (kind, url) in [StoreFileKind.registry: fixture.root.registry, .agentStatus: fixture.root.agentStore, .uiState: fixture.root.uiStore] {
            shared[kind] = try await SharedDatabase.open(url, kind: kind, modules: modules, profile: .host).database
        }
        let databases = shared
        let commits: [StoreFileKind: @Sendable () async throws -> Void] = [
            .accountStore: { try await writer.insertProbe(label: "probe") },
            .inbox: { _ = try await inbox.append(try InboxFixtures.command(kind: "sync.markRead", version: 1)) },
            .registry: { try await Self.insertNote(into: databases[.registry]) },
            .agentStatus: { try await Self.insertNote(into: databases[.agentStatus]) },
            .uiState: { try await Self.insertNote(into: databases[.uiState]) },
        ]
        for kind in StoreFileKind.allCases {
            try await commits[kind]?()
        }

        // Act
        var syncs: [StoreFileKind: [String]] = [:]
        for kind in StoreFileKind.allCases {
            let before = world.ledger
            try await commits[kind]?()
            syncs[kind] = world.ledger.since(before).syncs.map(Self.describe)
        }

        // Assert
        #expect(syncs[.accountStore] == ["accounts/0123456789abcdef0123456789abcdef/store.sqlite-wal wal full"])
        #expect(syncs[.inbox] == ["accounts/0123456789abcdef0123456789abcdef/inbox.sqlite-wal wal full"])
        #expect(syncs[.registry] == ["registry.sqlite-wal wal full"])
        #expect(syncs[.agentStatus] == [])
        #expect(syncs[.uiState] == [])
    }

    /// Inserts one note into `database` in its own transaction.
    private static func insertNote(into database: SharedDatabase?) async throws {
        let database = try #require(database)
        try await database.write { txn throws(StoreFailure) in try txn.execute(NoteInsert.body, "note") }
    }

    /// `<file> <role> <strength>` of a ledger sync.
    private static func describe(_ event: SQLiteIOEvent) -> String {
        guard case .sync(let flags) = event.operation else {
            return "\(event.file) \(event.role) not a sync"
        }
        return "\(event.file) \(event.role) \(flags.strength)"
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
