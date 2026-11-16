package import FabricAPI
package import FabricCore
package import FabricStore

/// The owner's reads and writes of the account store's one `credentials` row (EI 1.5, 1.10), always inside
/// the fenced writer's transactions.
///
/// Readers in any process read the access token through `CredentialStore`; everything else about the row (the
/// refresh token, the OAuth session, the in-flight marker and the schedule) is the owner's, so it is read and
/// written here. Every token change is one transaction that stores both tokens, the next generation, the
/// refresh state and the schedule together, before anything uses the new access token (commit-before-act,
/// power-safe, attack R1-IC-14). Nothing about tokens is ever written to the Keychain.
///
/// ```swift
/// try await writer.write(.job(.accountCreation, trace), context: context) { txn throws(StoreFailure) in
///     try CredentialsRecord.create(NewCredentials(api: .legacy, tokens: tokens), in: &txn)
/// }
/// ```
package enum CredentialsRecord {
    /// The row with every sealed column opened, or `notWritten` before login stored it.
    package static func read(in txn: borrowing WriteTransaction) throws(StoreFailure) -> CredentialsLookup {
        guard let row = try txn.query(CredentialsRead.row, NoBindings()).first else {
            return .notWritten
        }
        let key = AccountSealedColumns.credentialsRowKey
        let access = try txn.unseal(row.access, column: AccountSealedColumns.accessToken, rowKey: key)
        let refresh = try row.refresh.map { sealed throws(StoreFailure) in
            RefreshToken(String(decoding: try txn.unseal(sealed, column: AccountSealedColumns.refreshToken, rowKey: key), as: UTF8.self))
        }
        let api: CredentialAPI
        switch (row.api, row.session) {
        case (.legacy, .none):
            api = .legacy
        case (.oauth, .some(let sealed)):
            api = .oauth(try OAuthSession.unsealed(try txn.unseal(sealed, column: AccountSealedColumns.oauthSession, rowKey: key)))
        case (.legacy, .some), (.oauth, .none):
            throw .corruptRow(RowLocation(module: .account, column: "oauth_session", defect: .outOfRange))
        }
        return .found(
            CredentialsSnapshot(
                generation: row.generation, api: api, access: AccessToken(String(decoding: access, as: UTF8.self)),
                refresh: RefreshTokenGrant(refresh), refreshState: row.state, schedule: row.schedule, tokenAccess: row.tokenAccess))
    }

    /// Whether `snapshot` holds the row: the commit point of an account's creation (EI 1.9), read without the key by
    /// `CreationRecovery` through a reader that opens nothing sealed.
    package static func exists(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> CredentialsPresence {
        try snapshot.query(CredentialsCount.rows, NoBindings()).first == 0 ? .notWritten : .written
    }

    /// Writes the first row of a new store: `generation` 0, `refresh_state = idle`, the schedule of `credentials`
    /// tokens and their access (EI 1.9, the creation transaction; a guest's token is stored with access `guest`, EI 1.36).
    package static func create(_ credentials: NewCredentials, in txn: inout WriteTransaction) throws(StoreFailure) {
        try write(
            .insert, generation: .initial, api: credentials.api, access: credentials.tokens.access,
            refresh: credentials.tokens.refresh, state: .idle, schedule: credentials.schedule, in: &txn)
        try setAccess(credentials.access, in: &txn)
    }

    /// Sets the stored token's access (EI 1.36): in the creation transaction, and in the upgrade's transaction that commits
    /// the upgraded token as a member's. A refresh or re-authentication keeps the access the row holds.
    static func setAccess(_ access: TokenAccess, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(CredentialsAccessUpdate.access, TokenAccessCode.code(of: access), effect: .bookkeeping)
    }

    /// Commits that a refresh request with the stored refresh token may reach the server (EI 1.10 step 2): the
    /// next owner replays it before anything else.
    static func markInFlight(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(CredentialsStateUpdate.state, RefreshState.inFlight, effect: .bookkeeping)
    }

    /// Forgets the stored refresh token after the server refused it (401 or 403, EI 1.10): that token can never succeed,
    /// so whichever process owns the account next reads a pair without one and never sends it; nothing is in flight, and
    /// `refresh_state = refused` tells that owner the session ends as `refreshTokenExpired` when the access token stops
    /// working.
    static func forgetRefreshToken(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(CredentialsRefreshForget.forget, RefreshState.refused, effect: .bookkeeping)
    }

    /// Stores a new pair at `generation` with `refresh_state = idle` and its schedule (EI 1.10 step 3). A pair
    /// whose answer carried no refresh token keeps `kept`, the refresh token it was refreshed with.
    static func rotate(
        to tokens: IssuedTokens, keeping kept: RefreshTokenGrant, generation: CredentialGeneration, api: CredentialAPI,
        schedule: TokenSchedule, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let refresh: RefreshTokenGrant =
            switch tokens.refresh {
            case .issued: tokens.refresh
            case .notIssued: kept
            }
        try write(
            .rotate, generation: generation, api: api, access: tokens.access, refresh: refresh, state: .idle,
            schedule: schedule, in: &txn)
    }

    /// Runs `statement` with every column of the row.
    private static func write(
        _ statement: CredentialsWrite, generation: CredentialGeneration, api: CredentialAPI, access: AccessToken,
        refresh: RefreshTokenGrant, state: RefreshState, schedule: TokenSchedule, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let sealedAccess = try TokenSealing.seal(access, in: txn)
        let sealedRefresh: SealedBlob? =
            switch refresh {
            case .notIssued: nil
            case .issued(let token): try TokenSealing.seal(token, in: txn)
            }
        let sealedSession: SealedBlob? =
            switch api {
            case .legacy:
                nil
            case .oauth(let session):
                try txn.seal(
                    session.sealedForm, column: AccountSealedColumns.oauthSession, rowKey: AccountSealedColumns.credentialsRowKey)
            }
        try txn.execute(
            statement,
            Parameters(
                generation.value, api.code, sealedAccess, sealedRefresh, sealedSession, state, schedule.dueAtColumn,
                schedule.expiresAtColumn),
            effect: .bookkeeping)
    }
}

/// What the creation transaction stores for a new device (EI 1.9).
package struct NewCredentials: Sendable, Equatable {
    /// The API that issued the tokens.
    package let api: CredentialAPI
    /// The tokens, with the answer's `Date` header or the process's estimate as their issue instant.
    package let tokens: IssuedTokens
    /// Which operations the token may carry (EI 1.36).
    package let access: TokenAccess

    /// Credentials of a full account's sign-in.
    package init(api: CredentialAPI, tokens: IssuedTokens) {
        self.init(api: api, tokens: tokens, access: .member)
    }

    /// Credentials of a sign-in whose token has `access`.
    package init(api: CredentialAPI, tokens: IssuedTokens, access: TokenAccess) {
        self.api = api
        self.tokens = tokens
        self.access = access
    }

    /// The schedule the row starts with.
    var schedule: TokenSchedule {
        TokenSchedule(lifetime: tokens.lifetime, issuedAt: tokens.issuedAt)
    }
}

/// The `credentials` row as the owner reads it, every sealed column opened.
package struct CredentialsSnapshot: Sendable, Equatable {
    /// The generation of the stored pair.
    package let generation: CredentialGeneration
    /// The API and, for OAuth, its session.
    package let api: CredentialAPI
    /// The access token.
    package let access: AccessToken
    /// The refresh token, when the server issued one.
    package let refresh: RefreshTokenGrant
    /// Whether a refresh with this generation's refresh token may have reached the server.
    package let refreshState: RefreshState
    /// The persisted schedule.
    package let schedule: TokenSchedule
    /// Which operations the token may carry (EI 1.36).
    package let tokenAccess: TokenAccess
}

/// Whether the store holds credentials yet.
package enum CredentialsLookup: Sendable, Equatable {
    /// The row.
    case found(CredentialsSnapshot)
    /// No row: the store's creation has not stored tokens.
    case notWritten
}

/// The `credentials` columns as stored, sealed columns still sealed.
private struct CredentialsRow: SQLRowDecodable, Sendable {
    /// `generation`.
    let generation: CredentialGeneration
    /// `auth_api`.
    let api: AuthAPI
    /// `access_token`.
    let access: SealedBlob
    /// `refresh_token`, `NULL` when the server issued none.
    let refresh: SealedBlob?
    /// `oauth_session`, `NULL` for legacy.
    let session: SealedBlob?
    /// `refresh_state`.
    let state: RefreshState
    /// `refresh_due_at` and `expires_at`.
    let schedule: TokenSchedule
    /// `access`; a code this build does not know reads as a guest's.
    let tokenAccess: TokenAccess

    /// Decodes the nine columns; a negative generation or an unknown API or refresh code is `corruptRow`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let rawGeneration = try row.int64(0)
        api = try row.code(AuthAPI.self, 1)
        access = try row.sealed(2)
        refresh = try row.optionalBlob(3).map(SealedBlob.init(bytes:))
        session = try row.optionalBlob(4).map(SealedBlob.init(bytes:))
        state = try row.code(RefreshState.self, 5)
        schedule = TokenSchedule(dueAtMilliseconds: try row.optionalInt64(6), expiresAtMilliseconds: try row.optionalInt64(7))
        tokenAccess = TokenAccessCode.access(of: try row.int64(8))
        guard let generation = try? CredentialGeneration(rawGeneration) else {
            throw row.failure(0, .outOfRange)
        }
        self.generation = generation
    }
}

/// Reads the whole row.
private enum CredentialsRead: StoreQuery {
    /// The one row.
    case row

    /// No parameters.
    typealias Bindings = NoBindings
    /// The decoded columns.
    typealias Row = CredentialsRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT generation, auth_api, access_token, refresh_token, oauth_session, refresh_state, refresh_due_at, expires_at,
          access
        FROM credentials WHERE id = 1
        """
    }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Writes every column of the row.
private enum CredentialsWrite: StoreStatement {
    /// The creation transaction's row.
    case insert
    /// A refresh or re-authentication.
    case rotate

    /// `generation, auth_api, access_token, refresh_token, oauth_session, refresh_state, refresh_due_at,
    /// expires_at`.
    typealias Bindings = Parameters<Int64, AuthAPI, SealedBlob, SealedBlob?, SealedBlob?, RefreshState, Int64?, Int64?>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .insert:
            """
            INSERT INTO credentials (id, generation, auth_api, access_token, refresh_token, oauth_session, refresh_state,
              refresh_due_at, expires_at) VALUES (1, ?, ?, ?, ?, ?, ?, ?, ?)
            """
        case .rotate:
            """
            UPDATE credentials SET generation = ?, auth_api = ?, access_token = ?, refresh_token = ?, oauth_session = ?,
              refresh_state = ?, refresh_due_at = ?, expires_at = ? WHERE id = 1
            """
        }
    }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Sets `refresh_state`.
private enum CredentialsStateUpdate: StoreStatement {
    /// The state column.
    case state

    /// The new state.
    typealias Bindings = RefreshState

    /// The SQL.
    var sql: StaticString { "UPDATE credentials SET refresh_state = ? WHERE id = 1" }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Clears `refresh_token` and sets `refresh_state`.
private enum CredentialsRefreshForget: StoreStatement {
    /// The refresh token and its state.
    case forget

    /// The new state.
    typealias Bindings = RefreshState

    /// The SQL.
    var sql: StaticString { "UPDATE credentials SET refresh_token = NULL, refresh_state = ? WHERE id = 1" }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Sets `access`.
private enum CredentialsAccessUpdate: StoreStatement {
    /// The access column.
    case access

    /// The access code.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "UPDATE credentials SET access = ? WHERE id = 1" }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Counts the row without opening a sealed column.
private enum CredentialsCount: StoreQuery {
    /// The number of rows: 0 or 1.
    case rows

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM credentials WHERE id = 1" }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Whether a store holds its `credentials` row.
package enum CredentialsPresence: Sendable, Equatable {
    /// The creation transaction committed it.
    case written
    /// No row: the creation transaction never committed.
    case notWritten
}
