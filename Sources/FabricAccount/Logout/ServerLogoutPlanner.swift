internal import FabricAPI
package import FabricCore
package import FabricStore
internal import os

/// Decides in `savingServerLogout` whether and how the account's session can be ended on the server after the
/// wipe (EI 1.11): it reads the credentials while the store still exists.
///
/// A protocol so the journal's unit tests can answer without a store; production uses
/// `StoreServerLogoutPlanner`, which runs the custody check and reads the sealed `credentials` row through a
/// reader.
package protocol ServerLogoutPlanner: Sendable {
    /// What the server logout of `account` will do.
    func plan(for account: RegisteredAccount) async -> ServerLogoutPlan
}

/// What `savingServerLogout` found.
package enum ServerLogoutPlan: Sendable, Equatable {
    /// The session can be ended with this record.
    case end(PendingLogoutRecord)
    /// No server logout is possible; the settings offer to delete the device from another signed-in session
    /// instead (EI 1.11).
    case notPossible(ServerLogoutImpossibility)
    /// The credentials cannot be read now; the step is tried again on the journal's next pass.
    case notNow(ServerLogoutDelay)
}

/// Why no server logout is possible.
package enum ServerLogoutImpossibility: Sendable, Equatable {
    /// The sealing key is gone (`keyMissing`), so the sealed tokens cannot be read.
    case keyMissing(KeyLoss)
    /// The custody check retired the store (copied from another Mac, rolled back, missing, or another store's
    /// device): its credentials are not this Mac's to spend, so nothing is sent.
    case storeRetired(RetirementReason)
    /// The store holds no credentials (its creation never stored them).
    case noCredentials
    /// The credentials row cannot be decoded.
    case credentialsUnreadable(StoreFailure)
}

/// Why the credentials cannot be read now.
package enum ServerLogoutDelay: Sendable, Equatable {
    /// The Keychain cannot answer now.
    case keychain(Unavailability)
    /// The custody check could not decide.
    case custodyUndecided(CustodyUndecided)
    /// The store could not be read now.
    case store(StoreFailure)
}

/// The production planner: the custody check of EI 1.7, then a reader over the store with the key it
/// published, reading the `credentials` row.
///
/// ```swift
/// let planner = StoreServerLogoutPlanner(custody: custody, custodian: custodian, paths: paths, profile: .agent)
/// switch await planner.plan(for: row) { ... }
/// ```
package struct StoreServerLogoutPlanner: ServerLogoutPlanner {
    /// The custody check, which publishes the key to the custodian's slot when the store is usable.
    private let custody: StoreCustody
    /// The custodian whose slot the reader unseals with.
    private let custodian: KeyCustodian
    /// The data root.
    private let paths: FabricPaths
    /// This process's connection profile.
    private let profile: ConnectionProfile

    /// A planner over the given custody objects and root.
    package init(custody: StoreCustody, custodian: KeyCustodian, paths: FabricPaths, profile: ConnectionProfile) {
        self.custody = custody
        self.custodian = custodian
        self.paths = paths
        self.profile = profile
    }

    /// Checks custody, then reads the credentials.
    package func plan(for account: RegisteredAccount) async -> ServerLogoutPlan {
        switch await custody.check(account.key, deadline: .background) {
        case .usable:
            return await readCredentials(of: account)
        case .waitingForKey(let reason):
            return .notNow(.keychain(reason))
        case .keyMissing(let loss):
            return .notPossible(.keyMissing(loss))
        case .retired(let reason):
            return .notPossible(.storeRetired(reason))
        case .undecided(let reason):
            return .notNow(.custodyUndecided(reason))
        }
    }

    /// The record of the stored credentials.
    private func readCredentials(of account: RegisteredAccount) async -> ServerLogoutPlan {
        let store = StoreLocation(root: paths, account: account.key)
        let read: LogoutStoreRead
        do throws(StoreFailure) {
            let readers = try ReaderPool(
                store: store, connections: try Self.oneReader(), profile: profile, sealing: custodian.sealingKey(for: account.key))
            read = try await readers.read { snapshot throws(StoreFailure) in
                LogoutStoreRead(credentials: try LogoutCredentials.read(in: snapshot), identity: try LogoutIdentityTokens.read(in: snapshot))
            }.value
        } catch {
            Log.identity.notice("server logout plan: credentials unreadable: \(String(describing: error), privacy: .public)")
            switch error {
            case .sealingKeyUnavailable(let reason): return .notNow(.keychain(reason))
            case .corrupt, .corruptRow, .schemaTooNew: return .notPossible(.credentialsUnreadable(error))
            case .fenced, .positionMoved, .diskFull, .io, .busy, .corruptProjection, .constraint, .projectionOrder:
                return .notNow(.store(error))
            }
        }
        switch read.credentials {
        case .found(let session):
            return .end(PendingLogoutRecord(homeserver: account.homeserver, session: session, identity: read.identity))
        case .notWritten:
            return .notPossible(.noCredentials)
        }
    }

    /// One reader connection: the plan reads one row once.
    private static func oneReader() throws(StoreFailure) -> ReaderCount {
        do {
            return try ReaderCount(1)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "reader count: \(error)"))
        }
    }
}

/// Reads the `credentials` row as the server logout needs it, on a reader snapshot (the owner's
/// `CredentialsRecord` reads inside the fenced writer, which the journal does not hold).
enum LogoutCredentials {
    /// The session the row describes, or `notWritten`.
    static func read(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> LogoutCredentialsLookup {
        guard let row = try snapshot.query(LogoutCredentialsQuery.row, NoBindings()).first else {
            return .notWritten
        }
        let key = AccountSealedColumns.credentialsRowKey
        let access = AccessToken(
            String(decoding: try snapshot.unseal(row.access, column: AccountSealedColumns.accessToken, rowKey: key), as: UTF8.self))
        switch (row.api, row.session) {
        case (.legacy, .none):
            return .found(.legacy(access))
        case (.oauth, .some(let sealed)):
            let session = try OAuthSession.unsealed(try snapshot.unseal(sealed, column: AccountSealedColumns.oauthSession, rowKey: key))
            let refresh = try row.refresh.map { sealed throws(StoreFailure) in
                RefreshToken(
                    String(decoding: try snapshot.unseal(sealed, column: AccountSealedColumns.refreshToken, rowKey: key), as: UTF8.self))
            }
            return .found(.oauth(OAuthEnding(session: session, access: access, refresh: RefreshTokenGrant(refresh))))
        case (.legacy, .some), (.oauth, .none):
            throw .corruptRow(RowLocation(module: .account, column: "oauth_session", defect: .outOfRange))
        }
    }
}

/// What the plan reads in one snapshot.
private struct LogoutStoreRead: Sendable {
    /// The credentials.
    let credentials: LogoutCredentialsLookup
    /// The identity tokens.
    let identity: [IdentityLogoutTarget]
}

/// The identity servers' tokens the store holds, for the server logout's best-effort identity logouts (EI 1.37); none
/// in a store whose `account` module predates `identity_session` (one no owner of this build migrated yet).
enum LogoutIdentityTokens {
    /// The tokens of `identity_session` whose server text still validates.
    static func read(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [IdentityLogoutTarget] {
        guard try snapshot.query(IdentitySessionTable.presence, NoBindings()).first == 1 else {
            return []
        }
        return try IdentitySessionRecord.tokens(otherThan: nil, in: snapshot).compactMap { held in
            held.server.map { IdentityLogoutTarget(server: $0, token: held.token) }
        }
    }
}

/// Whether `identity_session` exists.
private enum IdentitySessionTable: StoreQuery {
    /// The table's count in the schema: 0 or 1.
    case presence

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM sqlite_schema WHERE type = 'table' AND name = 'identity_session'" }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Whether the store holds credentials.
enum LogoutCredentialsLookup: Sendable {
    /// The session the credentials describe.
    case found(EndableSession)
    /// The store's creation never stored credentials.
    case notWritten
}

/// The columns the server logout reads, sealed columns still sealed.
struct LogoutCredentialsRow: SQLRowDecodable, Sendable {
    /// `auth_api`.
    let api: AuthAPI
    /// `access_token`.
    let access: SealedBlob
    /// `refresh_token`, `NULL` when the server issued none.
    let refresh: SealedBlob?
    /// `oauth_session`, `NULL` for legacy.
    let session: SealedBlob?

    /// Decodes `auth_api, access_token, refresh_token, oauth_session`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        api = try row.code(AuthAPI.self, 0)
        access = try row.sealed(1)
        refresh = try row.optionalBlob(2).map(SealedBlob.init(bytes:))
        session = try row.optionalBlob(3).map(SealedBlob.init(bytes:))
    }
}

/// Reads the one `credentials` row.
enum LogoutCredentialsQuery: StoreQuery {
    /// The row.
    case row

    /// No parameters.
    typealias Bindings = NoBindings
    /// The sealed columns.
    typealias Row = LogoutCredentialsRow

    /// The SQL.
    var sql: StaticString {
        "SELECT auth_api, access_token, refresh_token, oauth_session FROM credentials WHERE id = 1"
    }

    /// `account`.
    var module: SchemaModuleID { .account }
}
