package import FabricAPI
package import FabricStore

/// Which authentication API issued an account's stored tokens, and the access those tokens carry, as a reader in any
/// process sees them (EI 1.10, 1.36).
///
/// Actions that only the legacy API offers read it: a client "MUST only use the API that was used to obtain their
/// current access token" (client-server `_index.md`, "OAuth 2.0 API"), so `POST /login/get_token`, which authenticates
/// by UIA, is offered only to an account whose tokens the legacy `/login` issued (ES 1.8.11), and only to a member,
/// since `guest_access.md` does not list the endpoint (EI S12). Only the `auth_api` and `access` columns are read; no
/// sealed column is opened.
///
/// ```swift
/// let issuer = try await readers.read { snapshot throws(StoreFailure) in try CredentialsIssuer.read(in: snapshot) }.value
/// ```
package enum CredentialsIssuer: Sendable, Equatable {
    /// The tokens were issued through this API and carry this access (a guest's or a member's).
    case issuedBy(AuthAPI, access: TokenAccess)
    /// The store holds no credentials yet: its creation has not stored tokens.
    case notWritten

    /// The issuer `snapshot`'s `credentials` row names; an unknown code is `corruptRow`.
    package static func read(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> CredentialsIssuer {
        guard let row = try snapshot.query(CredentialsIssuerQuery.row, NoBindings()).first else {
            return .notWritten
        }
        return .issuedBy(row.api, access: row.access)
    }
}

/// The `auth_api` and `access` columns of the one `credentials` row.
private struct CredentialsIssuerRow: SQLRowDecodable, Sendable {
    /// `auth_api`.
    let api: AuthAPI
    /// `access`; a code this build does not know reads as a guest's, as `CredentialsRecord` reads it.
    let access: TokenAccess

    /// Decodes `auth_api` and `access`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        api = try row.code(AuthAPI.self, 0)
        access = TokenAccessCode.access(of: try row.int64(1))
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
    var sql: StaticString { "SELECT auth_api, access FROM credentials WHERE id = 1" }

    /// `account`.
    var module: SchemaModuleID { .account }
}
