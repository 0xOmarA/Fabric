package import FabricAPI
package import FabricCore
package import FabricStore

/// The owner's reads and writes of `identity_session` (EI 1.37): per identity server, the token Fabric registered there,
/// sealed, and whether the user agreed to clear-text lookups there.
///
/// The token is sealed under its server's row key and never leaves the account store but in the `Authorization` header
/// of a request to that server or the `id_access_token` of a homeserver request naming it; it dies with the store at
/// logout and in the wipe. Nothing about it is written to the Keychain.
///
/// ```swift
/// try IdentitySessionRecord.store(token, for: server, in: &txn)
/// let stored = try IdentitySessionRecord.token(for: server, in: txn)
/// ```
package enum IdentitySessionRecord {
    /// The token Fabric holds for `server`.
    package static func token<Store: IdentitySessionReading & ~Copyable>(for server: IdentityServerURL, in store: borrowing Store)
        throws(StoreFailure) -> StoredIdentityToken
    {
        guard let row = try store.query(IdentitySessionQuery.ofServer, server.baseText).first, let sealed = row.token else {
            return .none
        }
        let plaintext = try store.unseal(sealed, column: AccountSealedColumns.identityToken, rowKey: Array(server.baseText.utf8))
        return .token(IdentityAccessToken(String(decoding: plaintext, as: UTF8.self)))
    }

    /// Stores `token` as the one Fabric holds for `server`, replacing an earlier one.
    package static func store(_ token: IdentityAccessToken, for server: IdentityServerURL, in txn: inout WriteTransaction) throws(StoreFailure) {
        let sealed = try TokenSealing.seal(token, server: server.baseText, in: txn)
        try txn.execute(IdentityTokenWrite.token, Parameters(server.baseText, sealed), effect: .bookkeeping)
    }

    /// Forgets the token of `server`, keeping the lookup consent.
    package static func forget(_ server: IdentityServerURL, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(IdentitySessionClear.token, server.baseText, effect: .bookkeeping)
    }

    /// Every token Fabric holds for a server other than `kept`, the ones to log out when the user moves to `kept` or
    /// to none; a row whose server text no longer validates is returned for forgetting with no token to log out.
    package static func tokens<Store: IdentitySessionReading & ~Copyable>(otherThan kept: IdentityServerURL?, in txn: borrowing Store)
        throws(StoreFailure) -> [HeldIdentityToken]
    {
        var held: [HeldIdentityToken] = []
        for row in try txn.query(IdentityTokensQuery.held, NoBindings()) where row.server != kept?.baseText {
            guard let sealed = row.token else {
                continue
            }
            let plaintext = try txn.unseal(sealed, column: AccountSealedColumns.identityToken, rowKey: Array(row.server.utf8))
            held.append(HeldIdentityToken(serverText: row.server, token: IdentityAccessToken(String(decoding: plaintext, as: UTF8.self))))
        }
        return held
    }

    /// Forgets the token stored under `serverText`, the exact text a `HeldIdentityToken` names.
    package static func forget(serverText: String, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(IdentitySessionClear.token, serverText, effect: .bookkeeping)
    }

    /// Whether the user agreed to clear-text lookups at `server`.
    package static func unhashedConsent<Store: IdentitySessionReading & ~Copyable>(for server: IdentityServerURL, in store: borrowing Store)
        throws(StoreFailure) -> UnhashedLookupConsent
    {
        try store.query(IdentitySessionQuery.ofServer, server.baseText).first?.consent ?? .notGiven
    }

    /// Records that the user agreed to clear-text lookups at `server`.
    package static func recordUnhashedConsent(for server: IdentityServerURL, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(IdentityConsentWrite.consent, Parameters(server.baseText, UnhashedLookupConsent.given), effect: .bookkeeping)
    }
}

/// What `identity_session` holds for one server.
package enum StoredIdentityToken: Sendable, Equatable {
    /// No token: the next identity request registers first.
    case none
    /// This token.
    case token(IdentityAccessToken)
}

/// A token held for a server the account no longer uses, with the server text exactly as stored.
package struct HeldIdentityToken: Sendable, Equatable {
    /// The stored server text.
    package let serverText: String
    /// The token.
    package let token: IdentityAccessToken

    /// The token of `serverText`.
    package init(serverText: String, token: IdentityAccessToken) {
        self.serverText = serverText
        self.token = token
    }

    /// The server, when its text still validates.
    package var server: IdentityServerURL? {
        try? IdentityServerURL(validating: serverText)
    }
}

/// A transaction `identity_session` can be read in: a reader snapshot (whose pool holds the sealing key) or the writer's
/// transaction.
package protocol IdentitySessionReading: ~Copyable {
    /// Runs a query.
    func query<S: StoreQuery>(_ statement: S, _ bindings: S.Bindings) throws(StoreFailure) -> [S.Row]
    /// Opens a sealed value of one row.
    func unseal(_ blob: SealedBlob, column: SealedColumn, rowKey: [UInt8]) throws(StoreFailure) -> [UInt8]
}

/// Reader snapshots read the session.
extension ReadTransaction: IdentitySessionReading {}

/// The writer's transaction reads the session it is about to change.
extension WriteTransaction: IdentitySessionReading {}

/// One `identity_session` row.
private struct IdentitySessionRow: SQLRowDecodable, Sendable {
    /// `server`.
    let server: String
    /// `token`, `NULL` while none is held.
    let token: SealedBlob?
    /// `unhashed`.
    let consent: UnhashedLookupConsent

    /// Decodes `server, token, unhashed`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        server = try row.text(0)
        token = try row.optionalBlob(1).map(SealedBlob.init(bytes:))
        consent = try row.code(UnhashedLookupConsent.self, 2)
    }
}

/// Reads the row of one server.
private enum IdentitySessionQuery: StoreQuery {
    /// By server text.
    case ofServer

    /// The server text.
    typealias Bindings = String
    /// The row.
    typealias Row = IdentitySessionRow

    /// The SQL.
    var sql: StaticString { "SELECT server, token, unhashed FROM identity_session WHERE server = ?1" }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Reads every row that holds a token.
private enum IdentityTokensQuery: StoreQuery {
    /// In server order.
    case held

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = IdentitySessionRow

    /// The SQL.
    var sql: StaticString { "SELECT server, token, unhashed FROM identity_session WHERE token IS NOT NULL ORDER BY server" }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Writes a token, creating the row when the server has none.
private enum IdentityTokenWrite: StoreStatement {
    /// The token.
    case token

    /// The server text and the sealed token.
    typealias Bindings = Parameters<String, SealedBlob>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO identity_session (server, token) VALUES (?1, ?2) ON CONFLICT (server) DO UPDATE SET token = excluded.token"
    }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Writes the consent, creating the row when the server has none.
private enum IdentityConsentWrite: StoreStatement {
    /// The consent.
    case consent

    /// The server text and the consent.
    typealias Bindings = Parameters<String, UnhashedLookupConsent>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO identity_session (server, unhashed) VALUES (?1, ?2) ON CONFLICT (server) DO UPDATE SET unhashed = excluded.unhashed"
    }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Clears a token.
private enum IdentitySessionClear: StoreStatement {
    /// The token of one server.
    case token

    /// The server text.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "UPDATE identity_session SET token = NULL WHERE server = ?1" }

    /// `account`.
    var module: SchemaModuleID { .account }
}
