/// Constructs consent through an inferred initialiser in a file that is not allowlisted.
func wipe(_ sentence: String) -> DestructiveConsent { let consent: DestructiveConsent = .init(confirming: sentence); return consent }
