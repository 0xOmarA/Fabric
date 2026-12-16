import CryptoKit
import FabricCore
import FabricE2EE
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// An older copy of Fabric opened after a newer one (U-B-1): before it opens, registers or writes anything, it reads
/// every file's catalog read-only and steps aside when a newer copy moved any of them past what it understands. Files it
/// understands, or that an additive rule lets it keep writing, never stop it, and the check writes nothing.
@Suite(.scratchDirectory)
struct NewerStoreCheckTests {
    /// An idle inspection keeps SQLite's WAL index available. Another opener must still see a later change.
    /// Start with a regular inspection so SQLite has its empty log beside the newly created store.
    @Test func launchReusesOnlyTheIndexAndReleasesEveryInspection() async throws {
        // Arrange
        let root = try await Self.root()
        let file = root.store.store.paths.store
        let modules = try AccountComposition.accountModules()
        let census = ResourceCensus.standalone()
        let connections = CensusMeasure.live(CensusName("sqlite.connections"))
        let catalogs = LaunchCatalogs()
        _ = try await StoreFileAccess.read(file, kind: .accountStore, modules: modules, profile: .app)
        let before = try FolderDigest.of(root.paths.root)
        let newer = NewerAccountStore.steppedForward

        // Act
        let access = try await StoreFileAccess.read(
            file, kind: .accountStore, modules: modules, profile: .app, census: census, keeping: catalogs)
        let after = try FolderDigest.of(root.paths.root)
        let held = census.snapshot()[connections]
        try RawFile.execute(newer.sql, on: file)
        let finding = await NewerStoreCheck.survey(root.paths, profile: .app, keeping: catalogs)
        catalogs.close()

        // Assert
        #expect(access == .present(.writable))
        #expect(after == before)
        #expect(held == 1)
        #expect(finding == .newer(.accountStore(root.store.store.account), newer.version))
        #expect(census.snapshot()[connections] == 0)
    }

    /// The account store at this build's versions, and a registry, agent and UI file of this build's: nothing is newer.
    @Test func filesOfThisBuildAreNotNewer() async throws {
        // Arrange
        let root = try await Self.root()

        // Act
        let finding = await NewerStoreCheck.survey(root.paths, profile: .app)

        // Assert
        #expect(finding == .noneNewer)
    }

    /// An account store a newer build stepped forward, or that holds a module this build does not know, is newer: the
    /// store and the version are named, and no file under the data root changed, none was added or removed.
    @Test(arguments: NewerAccountStore.allCases)
    func aNewerAccountStoreIsFoundAndNothingIsWritten(_ newer: NewerAccountStore) async throws {
        // Arrange
        let root = try await Self.root()
        try RawFile.execute(newer.sql, on: root.store.store.paths.store)
        let before = try FolderDigest.of(root.paths.root)

        // Act
        let finding = await NewerStoreCheck.survey(root.paths, profile: .app)
        let after = try FolderDigest.of(root.paths.root)

        // Assert
        #expect(finding == .newer(.accountStore(root.store.store.account), newer.version))
        #expect(after == before, "changed: \(Set(before.keys).union(after.keys).filter { before[$0] != after[$0] }.sorted())")
    }

    /// A shared file is additive: a newer module version there is one this build keeps writing, so it is not newer;
    /// a floor above this build is.
    @Test func aSharedFileIsNewerOnlyWhenItsFloorExcludesThisBuild() async throws {
        // Arrange
        let root = try await Self.root()
        try RawFile.execute("UPDATE schema_module SET version = version + 5 WHERE module = 'device_preference'", on: root.paths.registry)
        let additive = await NewerStoreCheck.survey(root.paths, profile: .app)
        let above = BuildIdentity.buildNumber.value + 1
        try RawFile.execute("UPDATE schema_module SET min_writer_build = \(above) WHERE module = 'device_preference'", on: root.paths.registry)
        let version = try RawFile.integer("SELECT version FROM schema_module WHERE module = 'device_preference'", on: root.paths.registry)

        // Act
        let floored = await NewerStoreCheck.survey(root.paths, profile: .app)

        // Assert
        #expect(additive == .noneNewer)
        #expect(floored == .newer(.registry, try SchemaVersion(version)))
    }

    /// A wiped account's tombstone (`accounts/.wipe-<key>`) is not an account: a newer store left in it never stops a
    /// launch.
    @Test func aWipedAccountsTombstoneIsNotRead() async throws {
        // Arrange
        let root = try await Self.root()
        try RawFile.execute("UPDATE schema_module SET version = version + 1 WHERE module = 'e2ee'", on: root.store.store.paths.store)
        let folder = root.store.store.paths.directory
        try FileManager.default.moveItem(
            at: folder, to: folder.deletingLastPathComponent().appending(path: ".wipe-" + root.store.store.account.rawValue, directoryHint: .isDirectory))

        // Act
        let finding = await NewerStoreCheck.survey(root.paths, profile: .app)

        // Assert
        #expect(finding == .noneNewer)
    }

    /// A data root with one account store of this build's modules, and the registry, `agent.sqlite` and `ui.sqlite`
    /// files as this build opens them.
    private static func root() async throws -> CheckedRoot {
        let store = try await CryptoStore.fresh()
        let paths = FabricPaths(root: store.rootURL)
        _ = try await DevicePreferences.open(paths, profile: .app, signals: LocalOnlySignals())
        _ = try await AgentStatusStore.open(paths, profile: .app)
        _ = try await SharedDatabase.open(paths.uiStore, kind: .uiState, modules: .empty, profile: .app)
        return CheckedRoot(store: store, paths: paths)
    }
}

/// A data root the check reads.
struct CheckedRoot {
    /// Its account store.
    let store: CryptoStore
    /// Its paths.
    let paths: FabricPaths
}

/// How a newer build left the account store.
enum NewerAccountStore: CaseIterable, Sendable {
    /// It stepped `e2ee` one version past this build's.
    case steppedForward
    /// It added a module this build does not know.
    case addedAModule

    /// The change, in SQL.
    var sql: String {
        switch self {
        case .steppedForward: "UPDATE schema_module SET version = \(E2EEModule.currentVersion.value + 1) WHERE module = 'e2ee'"
        case .addedAModule: "INSERT INTO schema_module (module, version, min_reader_build, min_writer_build) VALUES ('later', 2, 0, 0)"
        }
    }

    /// The version the check names.
    var version: SchemaVersion {
        switch self {
        case .steppedForward: (try? E2EEModule.currentVersion.next()) ?? E2EEModule.currentVersion
        case .addedAModule: .second
        }
    }
}

/// Every file under a folder with the SHA-256 of its bytes, by path relative to the folder; a WAL database's `-shm` index is
/// left out: every reader moves its read marks, and it holds no data (SQLite rebuilds it from the database and the log).
enum FolderDigest {
    /// The files under `folder`.
    static func of(_ folder: URL) throws -> [String: String] {
        var digests: [String: String] = [:]
        let base = folder.resolvingSymlinksInPath().path(percentEncoded: false)
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return digests
        }
        for case let url as URL in walk where try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true && !url.lastPathComponent.hasSuffix("-shm") {
            let path = url.resolvingSymlinksInPath().path(percentEncoded: false)
            digests[String(path.dropFirst(base.count))] = SHA256.hash(data: try Data(contentsOf: url)).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        }
        return digests
    }
}
