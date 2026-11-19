import FabricAPI
import FabricAccount
import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The registry's step from version 3 to 4 (EI 1.11): a registry an earlier build wrote, holding an owed server sign-out,
/// opens in this build with the row kept, no beginning recorded until its first failed attempt (from which its thirty
/// days count), an empty notice table that takes a notice, and the catalog at version 4 with no floor raised.
@Suite(.scratchDirectory)
struct RegistryVersionFourTests {
    /// A version 3 registry with an owed server logout migrates without losing it.
    @Test func aVersionThreeRegistryKeepsItsOwedSignOutAndGainsTheNotices() async throws {
        // Arrange
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "registry-v3"))
        let account = try AccountKey(String(repeating: "d", count: 32))
        let homeserver = try HomeserverURL(validating: "https://example.org")
        let current = try await PendingServerLogouts.open(paths, profile: .host)
        try await current.save(account, homeserver: homeserver, api: .legacy, begun: ServerInstant(milliseconds: 1_000))
        await current.close()
        try Self.downgradeToVersionThree(paths.registry)
        let earlierRow = try Self.pendingRowColumns(paths.registry)

        // Act
        let reopened = try await PendingServerLogouts.open(paths, profile: .host)
        let migrated = try await reopened.lookup(account)
        _ = try await reopened.recordFailure(account, .connectivity, now: ServerInstant(milliseconds: 5_000))
        let afterFailure = try await reopened.lookup(account)
        try await reopened.addNotice(account, user: try UserId("@dana:example.org"), kind: .couldNotTry)
        let notices = try await reopened.signOutNotices(among: [])
        let catalog = try Self.catalog(paths.registry)

        // Assert
        #expect(earlierRow == 5)
        guard case .owed(let row) = migrated, case .owed(let failed) = afterFailure else {
            Issue.record("the owed server logout did not survive the migration")
            return
        }
        #expect(row.homeserver == homeserver && row.attempts == 0 && row.begun == nil)
        #expect(failed.begun == ServerInstant(milliseconds: 5_000))
        #expect(notices == [SignOutNotice(account: account, user: try UserId("@dana:example.org"), kind: .couldNotTry)])
        #expect(catalog.version == 4 && catalog.minReader == 0 && catalog.minWriter == 0)
    }

    /// Turns a registry file back into version 3: `begun_at` and the notice table gone, the catalog at 3.
    private static func downgradeToVersionThree(_ url: URL) throws {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        try connection.execute("ALTER TABLE pending_server_logout DROP COLUMN begun_at")
        try connection.execute("DROP TABLE server_logout_notice")
        try connection.execute("UPDATE schema_module SET version = 3 WHERE module = 'registry'")
    }

    /// How many columns `pending_server_logout` has.
    private static func pendingRowColumns(_ url: URL) throws -> Int {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let statement = try connection.prepared("SELECT count(*) FROM pragma_table_info('pending_server_logout')")
        guard try statement.step() == .row, case .integer(let count) = statement.column(at: 0) else {
            throw FixtureError.registrySetup
        }
        return Int(count)
    }

    /// The registry module's catalog row: its version and its reader and writer floors.
    private static func catalog(_ url: URL) throws -> (version: Int64, minReader: Int64, minWriter: Int64) {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let statement = try connection.prepared("SELECT version, min_reader_build, min_writer_build FROM schema_module WHERE module = 'registry'")
        guard try statement.step() == .row, case .integer(let version) = statement.column(at: 0), case .integer(let reader) = statement.column(at: 1),
            case .integer(let writer) = statement.column(at: 2)
        else {
            throw FixtureError.registrySetup
        }
        return (version, reader, writer)
    }
}
