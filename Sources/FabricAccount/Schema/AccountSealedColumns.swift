package import FabricStore

/// The sealed columns of module `account` and the row key their associated data binds (DC 2.4, EI 1.5).
///
/// `credentials` holds exactly one row (`id = 1`), so every sealed credential binds the same row key: the
/// row's `id` as eight big-endian bytes. A token sealed into `access_token` therefore never authenticates as
/// a `refresh_token`, and a credential copied from another store fails under that store's key. The
/// credential store (EI 1.10) seals and opens through these descriptors, so the convention lives with the
/// schema it describes.
///
/// ```swift
/// let sealed = try txn.seal(tokenBytes, column: AccountSealedColumns.accessToken, rowKey: AccountSealedColumns.credentialsRowKey)
/// ```
package enum AccountSealedColumns {
    /// `credentials.access_token`: the sealed access token.
    package static let accessToken = SealedColumn(module: .account, table: "credentials", column: "access_token")
    /// `credentials.refresh_token`: the sealed refresh token.
    package static let refreshToken = SealedColumn(module: .account, table: "credentials", column: "refresh_token")
    /// `credentials.oauth_session`: the sealed OAuth session (issuer, client and endpoints).
    package static let oauthSession = SealedColumn(module: .account, table: "credentials", column: "oauth_session")
    /// The row key of the one `credentials` row: `id = 1` as eight big-endian bytes.
    package static let credentialsRowKey: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 1]
    /// `identity_session.token`: an identity server's token, sealed under the row key of its server's URL text (its
    /// UTF-8 bytes), so a token never opens as another server's (EI 1.37).
    package static let identityToken = SealedColumn(module: .account, table: "identity_session", column: "token")
}
