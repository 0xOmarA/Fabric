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

/// Suspends until `count` returns at most `target`, yielding the main actor between checks so the tasks it counts can
/// run to their end, or until the test is cancelled (its time limit ran out, which then fails on the count).
///
/// A task that ends gives no observation callback, so its end is awaited by yielding rather than by `untilChanged`.
@MainActor
func untilAtMost(_ target: Int, _ count: @MainActor () -> Int) async {
    while count() > target, !Task.isCancelled {
        await Task.yield()
    }
}
