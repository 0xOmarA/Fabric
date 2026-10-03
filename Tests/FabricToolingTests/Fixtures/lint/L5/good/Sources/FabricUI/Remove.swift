/// An allowlisted consent constructor.
func wipe() -> DestructiveConsent { DestructiveConsent(reason: .logout) }

/// The allowlisted explicit and inferred forms.
func wipeExplicit(_ sentence: String) -> DestructiveConsent { DestructiveConsent.init(confirming: sentence) }

/// The allowlisted inferred form.
func wipeInferred(_ sentence: String) -> DestructiveConsent { .init(confirming: sentence) }
