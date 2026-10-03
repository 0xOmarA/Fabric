/// Constructs consent through the explicit initialiser in a file that is not allowlisted.
func wipe(_ sentence: String) -> DestructiveConsent { DestructiveConsent.init(confirming: sentence) }
