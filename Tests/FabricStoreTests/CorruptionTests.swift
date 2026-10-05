import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Corruption policies per file kind (backbone 2.4, 5.2, 5.4; BB-A29 unit variant).
@Suite(.scratchDirectory)
struct CorruptionTests {
    /// The bytes flipped in every damaged file: the start of the first page's b-tree, right after the
    /// 100-byte header, which holds the schema table, so every first statement sees the damage.
    private static let damage = 100..<160

    /// BB-A29 unit variant (the full BB-A29 with delivery running is W10.3's): byte flips in closed crash-safe
    /// files rename them aside and create new ones under `recreate`; the account store, the inbox and the
    /// registry stay byte-identical under `salvageReadOnly`.
    @Test func corruptCrashSafeFileIsRecreatedAndPowerSafeFileIsNotTouched() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let notes = try SchemaModuleSet([NoteModule.self])
        let crashSafe: [(StoreFileKind, URL)] = [(.agentStatus, fixture.root.agentStore), (.uiState, fixture.root.uiStore)]
        let registry = fixture.root.registry
        for (kind, url) in crashSafe + [(.registry, registry)] {
            try await Self.seedNote(url, kind: kind, modules: notes)
        }
        try await Self.seedInbox(fixture)
        let damaged = [fixture.root.agentStore, fixture.root.uiStore, registry, fixture.store.paths.inbox, fixture.store.paths.store]
        try damaged.forEach { try FileBytes.flip($0, range: Self.damage) }
        let damagedDigests = try damaged.map(FileBytes.databaseDigests)

        // Act
        var recreated: [URL] = []
        var contents: [[String]] = []
        for (kind, url) in crashSafe {
            let opening = try await SharedDatabase.open(url, kind: kind, modules: notes, profile: .host)
            guard case .recreated(let database, let aside) = opening else {
                Issue.record("\(kind) was not recreated")
                continue
            }
            contents.append(try await database.read { txn throws(StoreFailure) in try txn.query(NoteBodies.all, NoBindings()) })
            recreated.append(aside)
        }
        let registryFailure = await #expect(throws: StoreFailure.self) {
            _ = try await SharedDatabase.open(registry, kind: .registry, modules: notes, profile: .host)
        }
        let inboxFailure = await #expect(throws: StoreFailure.self) {
            _ = try await InboxWriter.open(fixture.store.paths, profile: .host, sealing: fixture.keys, modules: .inbox)
        }
        let storeFailure = await #expect(throws: OwnershipFailure.self) {
            _ = try await fixture.acquirer().acquire(fixture.store, as: .app, wait: .immediate)
        }

        // Assert
        #expect(recreated.map(\.lastPathComponent) == ["agent.sqlite.corrupt-1", "ui.sqlite.corrupt-1"])
        #expect(try recreated.map(FileBytes.digest) == [damagedDigests[0][0], damagedDigests[1][0]])
        #expect(contents == [[], []])
        #expect(registryFailure == .corrupt)
        #expect(inboxFailure == .corrupt)
        #expect(storeFailure == .store(.corrupt))
        #expect(try Array(damaged.dropFirst(2)).map(FileBytes.databaseDigests) == Array(damagedDigests.dropFirst(2)))
        #expect(try FileBytes.names(in: fixture.store.paths.directory).filter { $0.contains("corrupt") } == [])
    }

    /// A recreated file that is damaged again is renamed to the next free aside name, `.corrupt-2`, beside the kept
    /// `.corrupt-1`: an earlier copy is never overwritten (backbone 5.2).
    @Test func secondDamageOfARecreatedFileTakesTheNextAsideName() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "store")
        let url = root.appending(path: "agent.sqlite")
        let notes = try SchemaModuleSet([NoteModule.self])
        try await Self.seedNote(url, kind: .agentStatus, modules: notes)
        try FileBytes.flip(url, range: Self.damage)
        try await Self.reopen(url, kind: .agentStatus, modules: notes)
        try FileBytes.flip(url, range: Self.damage)

        // Act
        let opening = try await SharedDatabase.open(url, kind: .agentStatus, modules: notes, profile: .agent)

        // Assert
        guard case .recreated(_, let aside) = opening else {
            Issue.record("the damaged file was not recreated")
            return
        }
        #expect(aside.lastPathComponent == "agent.sqlite.corrupt-2")
        #expect(try FileBytes.names(in: root).filter { $0.hasSuffix(".corrupt-1") || $0.hasSuffix(".corrupt-2") }
            == ["agent.sqlite.corrupt-1", "agent.sqlite.corrupt-2"])
    }

    /// Creates a shared database with one note and closes it, so its WAL is checkpointed into the file.
    private static func seedNote(_ url: URL, kind: StoreFileKind, modules: SchemaModuleSet) async throws {
        let database = try await SharedDatabase.open(url, kind: kind, modules: modules, profile: .host).database
        try await database.write { txn throws(StoreFailure) in try txn.execute(NoteInsert.body, "kept") }
    }

    /// Opens and closes a shared database (recreating it when damaged).
    private static func reopen(_ url: URL, kind: StoreFileKind, modules: SchemaModuleSet) async throws {
        _ = try await SharedDatabase.open(url, kind: kind, modules: modules, profile: .host)
    }

    /// Creates the inbox with one command and closes it.
    private static func seedInbox(_ fixture: StoreFixture) async throws {
        let inbox = try await InboxWriter.open(fixture.store.paths, profile: .host, sealing: fixture.keys, modules: .inbox)
        _ = try await inbox.append(InboxFixtures.command(kind: "probe.kind", version: 1))
    }
}
