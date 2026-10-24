import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// What the `account` module's step from version 1 makes of a store written before guests existed (EI 1.36, PLAN W12.4
/// `aBuildBeforeTheStepsCannotOwnAGuestStoreOrAdvanceItsJournal`): the columns the step adds must read as a member's
/// token whose identity gate was confirmed with the server marker, or every existing member would be taken for a guest.
@Suite(.serialized, .scratchDirectory)
struct AccountGuestColumnsMigrationTests {
    /// Every checked-in fixture of an `account` version from before the guest columns (`account-v1.sqlite`) is migrated by
    /// the owner to this build's version; its token then reads as a member's through the decoding `CredentialStore` uses
    /// (`TokenAccessCode`, where every code but the member's reads as a guest's), its gate basis as `serverMarker`
    /// through FabricE2EE's `IdentityBindingStore`, and its upgrade journal is empty. A default of `guest` or
    /// `localEvidence` in the step's `ALTER` statements fails each check.
    @Test func accountStoresFromBeforeTheGuestStepsReadAsMembersWithGateBasisServerMarker() async throws {
        // Arrange
        let older = FixtureVersions(module: AccountModule.id, current: AccountModule.currentVersion).all
            .filter { $0.version < .second }
        let stores = try older.map { try CryptoStore.copyOfFixture($0.module, $0.version) }

        // Act
        var columns: [MigratedGuestColumns] = []
        for store in stores {
            columns.append(try await MigratedGuestColumns.read(after: store))
        }

        // Assert
        #expect(older.map(\.version) == [.first])
        #expect(columns.count == older.count)
        for read in columns {
            #expect(read.version == AccountModule.currentVersion.value)
            #expect(read.access == [.member])
            #expect(read.basis == .serverMarker)
            #expect(read.upgradeRows == 0)
        }
    }
}

/// The guest columns of one migrated fixture.
struct MigratedGuestColumns: Sendable {
    /// The `account` module's catalog version after the migration.
    let version: Int64
    /// The access of each credentials row, decoded as `CredentialStore` decodes it.
    let access: [TokenAccess]
    /// The identity gate's basis.
    let basis: IdentityGateBasis?
    /// The rows of the upgrade journal.
    let upgradeRows: Int64

    /// Runs the owner's pending migrations on `store`, then reads the columns the step from version 1 added.
    static func read(after store: CryptoStore) async throws -> MigratedGuestColumns {
        let writer = try await store.writer()
        _ = try await writer.runPendingMigrations(store.modules, trace: TraceID.random(), context: CryptoStore.context)
        await writer.release()
        let version = try RawFile.integer("SELECT version FROM schema_module WHERE module = 'account'", on: store.store.paths.store)
        return try await CryptoStore.read(try store.readers()) { snapshot throws(StoreFailure) in
            let basis: IdentityGateBasis? =
                switch try IdentityBindingStore.binding(in: snapshot) {
                case .bound(let binding): binding.basis
                case .unbound: nil
                }
            return MigratedGuestColumns(
                version: version,
                access: try snapshot.query(GuestColumnsQuery.access, NoBindings()).map(TokenAccessCode.access(of:)),
                basis: basis,
                upgradeRows: try snapshot.query(GuestColumnsQuery.upgradeRows, NoBindings()).first ?? 0)
        }
    }
}

/// Raw reads of the columns and table the step from version 1 adds.
private enum GuestColumnsQuery: StoreQuery {
    /// `credentials.access` of every row.
    case access
    /// The number of `guest_upgrade` rows.
    case upgradeRows

    /// No parameters.
    typealias Bindings = NoBindings
    /// One stored code or count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .access: "SELECT access FROM credentials ORDER BY id"
        case .upgradeRows: "SELECT COUNT(*) FROM guest_upgrade"
        }
    }

    /// `account`.
    var module: SchemaModuleID { .account }
}
