import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// `StoreSyncs` (backbone 2.4): a connection whose profile skips the syncs, the test host's only, commits with no sync
/// at all, as the test VFS's sync ledger sees the disk, while the same commits under the declared profiles sync their
/// write-ahead log as the file's durability promises; and the bundled roles' profiles declare their syncs.
@Suite(.scratchDirectory)
struct StoreSyncsTests {
    /// The account store's writer and a power-safe shared file (the registry): under the test host's skipping profile a
    /// commit issues no sync and the connection reads `synchronous = OFF`, `fullfsync = 0`, `checkpoint_fullfsync = 0`;
    /// under the host's declared profile the same commits sync each file's log once, in full.
    @Test func skippingProfileCommitsWithNoSyncAndTheDeclaredOneSyncsAsTheFilePromises() async throws {
        // Arrange
        var syncs: [StoreSyncs: [String]] = [:]
        var reports: [StoreSyncs: [DurabilityReport]] = [:]
        let modules = try SchemaModuleSet([NoteModule.self])

        // Act
        for choice in [StoreSyncs.declared, .skippedByTheTestHost] {
            let root = try TestScratch.newFolder(named: "syncs")
            let world = try TestStorage.world(at: root)
            let fixture = try StoreFixture(rootURL: root)
            let profile = ConnectionProfile.host.making(choice)
            let writer = try await fixture.writer(checkpoints: .manual, profile: profile)
            let registry = try await SharedDatabase.open(fixture.root.registry, kind: .registry, modules: modules, profile: profile).database
            try await writer.insertProbe(label: "first")
            try await registry.write { txn throws(StoreFailure) in try txn.execute(NoteInsert.body, "first") }
            let before = world.ledger
            try await writer.insertProbe(label: "second")
            try await registry.write { txn throws(StoreFailure) in try txn.execute(NoteInsert.body, "second") }
            syncs[choice] = world.ledger.since(before).syncs.map { "\($0.file) \($0.role)" }
            reports[choice] = [try await writer.durabilityReport(), try await registry.durabilityReport()]
        }

        // Assert
        #expect(syncs[.declared] == ["accounts/0123456789abcdef0123456789abcdef/store.sqlite-wal wal", "registry.sqlite-wal wal"])
        #expect(syncs[.skippedByTheTestHost] == [])
        #expect(reports[.declared]?.map(\.synchronous) == [.full, .full])
        #expect(reports[.skippedByTheTestHost]?.map(\.synchronous) == [.off, .off])
        #expect(reports[.skippedByTheTestHost]?.map(\.fullfsync) == [.disabled, .disabled])
        #expect(reports[.skippedByTheTestHost]?.map(\.checkpointFullfsync) == [.disabled, .disabled])
    }

    /// The profiles the bundled roles open their stores with, and every role's own, declare their syncs: only an
    /// explicit `making(.skippedByTheTestHost)` skips them.
    @Test func everyRolesProfileDeclaresItsSyncs() {
        // Arrange
        let roles: [ProcessRole] = [.app, .agent, .host]

        // Act
        let profiles = [ConnectionProfile.app, .agent, .host] + roles.map(ConnectionProfile.init)

        // Assert
        #expect(profiles.allSatisfy { $0.syncs == .declared })
        #expect(ConnectionProfile.host.making(.skippedByTheTestHost).syncs == .skippedByTheTestHost)
    }
}
