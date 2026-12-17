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
        let store = try CryptoStore.copyOfFixture(AccountModule.id, .first)
        let read = try await MigratedGuestColumns.read(after: store)
        #expect(read.access == [.member])
        #expect(read.basis == .serverMarker)
        #expect(read.upgradeRows == 0)
    }
}

/// The guest columns of one migrated fixture.
struct MigratedGuestColumns: Sendable {
    /// The access of each credentials row, decoded as `CredentialStore` decodes it.
    let access: [TokenAccess]
    let basis: IdentityGateBasis?
    /// The rows of the upgrade journal.
    let upgradeRows: Int64

    /// Runs the owner's pending migrations on `store`, then reads the columns the step from version 1 added.
    static func read(after store: CryptoStore) async throws -> MigratedGuestColumns {
        let writer = try await store.writer()
        _ = try await writer.runPendingMigrations(store.modules, trace: TraceID.random(), context: CryptoStore.context)
        await writer.release()
        return try await CryptoStore.read(try store.readers()) { snapshot throws(StoreFailure) in
            let basis: IdentityGateBasis? =
                switch try IdentityBindingStore.binding(in: snapshot) {
                case .bound(let binding): binding.basis
                case .unbound: nil
                }
            return MigratedGuestColumns(
                access: try snapshot.query(GuestColumnsQuery.access, NoBindings()).map(TokenAccessCode.access(of:)),
                basis: basis,
                upgradeRows: try snapshot.query(GuestColumnsQuery.upgradeRows, NoBindings()).first ?? 0)
        }
    }
}

/// Raw reads of the columns and table the step from version 1 adds.
private enum GuestColumnsQuery: StoreQuery, AccountStatement {
    /// `credentials.access` of every row.
    case access
    /// The number of `guest_upgrade` rows.
    case upgradeRows

    /// No parameters.
    typealias Bindings = NoBindings
    /// One stored code or count.
    typealias Row = Int64

    var sql: StaticString {
        switch self {
        case .access: "SELECT access FROM credentials ORDER BY id"
        case .upgradeRows: "SELECT COUNT(*) FROM guest_upgrade"
        }
    }
}
