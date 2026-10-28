/// Waits for the signal.
func waitForSignal(_ register: (CheckedContinuation<Void, Never>) -> Void) async {
    await withCheckedContinuation { continuation in register(continuation) }
}

/// Waits for the reply or its failure.
func waitForReply(_ register: (CheckedContinuation<Int, any Error>) -> Void) async throws -> Int {
    try await withCheckedThrowingContinuation { register($0) }
}

/// The same, without the checks.
func waitUnchecked(_ register: (UnsafeContinuation<Void, Never>) -> Void) async {
    await withUnsafeContinuation { register($0) }
}

/// And throwing.
func waitUncheckedThrowing(_ register: (UnsafeContinuation<Void, any Error>) -> Void) async throws {
    try await withUnsafeThrowingContinuation { register($0) }
}
