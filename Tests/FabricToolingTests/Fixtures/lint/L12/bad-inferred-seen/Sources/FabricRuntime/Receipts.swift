/// Builds evidence through an inferred seen initialiser in a file that is not allowlisted.
func evidence() -> ReadEvidence { .init(seen: .now) }
