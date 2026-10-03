/// The attention gate may build evidence.
func evidence() -> ReadEvidence { ReadEvidence(kind: .seen) }

/// The allowlisted explicit initialiser.
func explicitEvidence() -> ReadEvidence { ReadEvidence.init(seen: .now) }

/// The allowlisted inferred initialisers.
func inferredEvidence() -> [ReadEvidence] { [.init(seen: .now), .init(userAction: .markRead)] }
