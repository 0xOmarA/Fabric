/// Test code is outside the rule (L17 and L19 own it).
func rawInTests() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in continuation.resume() }
}
