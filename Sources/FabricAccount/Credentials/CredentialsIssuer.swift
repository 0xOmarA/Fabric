package import FabricStore

/// Which authentication API issued an account's stored tokens, as a reader in any process sees it (EI 1.10).
///
/// Actions that only the legacy API offers read it: a client "MUST only use the API that was used to obtain their
/// current access token" (client-server `_index.md`, "OAuth 2.0 API"), so `POST /login/get_token`, which authenticates
/// by UIA, is offered only to an account whose tokens the legacy `/login` issued (ES 1.8.11). Only the `auth_api`
/// column is read; no sealed column is opened.
///
/// ```swift
/// let issuer = try await readers.read { snapshot throws(StoreFailure) in try CredentialsIssuer.read(in: snapshot) }.value
/// ```
package enum CredentialsIssuer: Sendable, Equatable {
    /// The tokens were issued through this API.
    case issuedBy(AuthAPI)
    /// The store holds no credentials yet: its creation has not stored tokens.
    case notWritten

    /// The issuer `snapshot`'s `credentials` row names; an unknown code is `corruptRow`.
    package static func read(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> CredentialsIssuer {
        guard let row = try snapshot.query(CredentialsIssuerQuery.row, NoBindings()).first else {
            return .notWritten
        }
        return .issuedBy(row.api)
    }
}

/// The `auth_api` column of the one `credentials` row.
private struct CredentialsIssuerRow: SQLRowDecodable, Sendable {
    /// `auth_api`.
    let api: AuthAPI

    /// Decodes `auth_api`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        api = try row.code(AuthAPI.self, 0)
    }
}

/// Reads the API that issued the stored tokens.
private enum CredentialsIssuerQuery: StoreQuery {
    /// The one row.
    case row

    /// No parameters.
    typealias Bindings = NoBindings
    /// The decoded column.
    typealias Row = CredentialsIssuerRow

    /// The SQL.
    var sql: StaticString { "SELECT auth_api FROM credentials WHERE id = 1" }

    /// `account`.
    var module: SchemaModuleID { .account }
}
