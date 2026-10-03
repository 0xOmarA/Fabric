/// Builds evidence through the explicit initialiser in a file that is not allowlisted.
func evidence() -> ReadEvidence { ReadEvidence.init(seen: .now) }
