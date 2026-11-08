/// The time kernel builds the tracked primitives from the raw ones.
func park(_ register: (CheckedContinuation<Void, Never>) -> Void) async {
    await withCheckedContinuation { register($0) }
    await withTaskGroup(of: Void.self) { _ in }
    for await _ in AsyncStream<Void> { $0.finish() } {}
}
