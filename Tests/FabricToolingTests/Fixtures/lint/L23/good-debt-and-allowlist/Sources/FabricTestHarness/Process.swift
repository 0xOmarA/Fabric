/// Waits for a real process to end.
func waitForExit(_ register: (CheckedContinuation<Int32, Never>) -> Void) async -> Int32 {
    await withCheckedContinuation { register($0) }
}
