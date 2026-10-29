/// Polls until a condition holds.
func waitUntil(
    _ what: String,
    within timeout: Duration,
    checkingEvery interval: Duration,
    _ condition: () async -> Bool
) async throws {}
