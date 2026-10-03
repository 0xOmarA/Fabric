/// An allowlisted reveal.
func header(_ token: AccessToken) -> String { token.revealForAuthorizationHeader() }
