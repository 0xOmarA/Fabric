/// Waits once.
func waitOnce(_ register: (CheckedContinuation<Void, Never>) -> Void) async {
    await withCheckedContinuation { register($0) }
}

/// Waits twice.
func waitTwice(_ register: (CheckedContinuation<Void, Never>) -> Void) async {
    await withCheckedContinuation { register($0) }
}
