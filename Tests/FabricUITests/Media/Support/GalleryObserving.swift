import Observation

/// Suspends until `read` returns something other than `old`, woken by the model's own observation callbacks rather
/// than by polling a clock.
///
/// The check and the registration happen on the main actor without a suspension between them, so a change cannot
/// slip in unobserved.
@MainActor
func untilChanged<Value: Equatable>(_ read: @escaping @MainActor () -> Value, from old: Value) async {
    while read() == old {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            withObservationTracking {
                _ = read()
            } onChange: {
                continuation.resume()
            }
        }
    }
}
