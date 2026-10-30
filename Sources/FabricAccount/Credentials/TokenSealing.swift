internal import FabricCore
internal import FabricStore

/// The one place FabricAccount reads a token's text to seal it into the account store (backbone 7.3, lint L5):
/// the access and refresh tokens of the `credentials` row, under the row key every sealed credential binds, and the
/// identity servers' tokens of `identity_session`, under their server's row key.
///
/// Opening goes the other way and needs no reveal: the unsealed bytes become a new wrapper at once.
enum TokenSealing {
    /// `access` sealed for `credentials.access_token`.
    static func seal(_ access: AccessToken, in txn: borrowing WriteTransaction) throws(StoreFailure) -> SealedBlob {
        try txn.seal(
            Array(access.revealForAuthorizationHeader().utf8), column: AccountSealedColumns.accessToken,
            rowKey: AccountSealedColumns.credentialsRowKey)
    }

    /// `token` sealed for `identity_session.token` of `server`.
    static func seal(_ token: IdentityAccessToken, server: String, in txn: borrowing WriteTransaction) throws(StoreFailure) -> SealedBlob {
        try txn.seal(Array(token.revealForAuthorizationHeader().utf8), column: AccountSealedColumns.identityToken, rowKey: Array(server.utf8))
    }

    /// `refresh` sealed for `credentials.refresh_token`.
    static func seal(_ refresh: RefreshToken, in txn: borrowing WriteTransaction) throws(StoreFailure) -> SealedBlob {
        try txn.seal(
            Array(refresh.revealForTokenRequest().utf8), column: AccountSealedColumns.refreshToken,
            rowKey: AccountSealedColumns.credentialsRowKey)
    }
}
