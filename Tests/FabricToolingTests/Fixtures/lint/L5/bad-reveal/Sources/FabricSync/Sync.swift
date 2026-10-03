/// Reveals a token in a file that is not allowlisted.
func header(_ token: AccessToken) -> String { token.revealForAuthorizationHeader() }
