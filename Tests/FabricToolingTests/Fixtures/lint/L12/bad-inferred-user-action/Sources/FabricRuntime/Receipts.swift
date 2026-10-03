/// Builds evidence through an inferred userAction initialiser in a file that is not allowlisted.
func evidence() -> ReadEvidence { .init(userAction: .markRead) }
