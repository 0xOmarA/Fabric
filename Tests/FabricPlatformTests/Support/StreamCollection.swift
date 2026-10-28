/// Collecting values from an `AsyncStream` or a `TrackedStream` without hanging a test: the collection ends after `count` values, when
/// the stream ends, or at the deadline, whichever comes first, and returns what arrived, so a missing value fails an
/// assertion on the returned data instead of blocking the run.
enum StreamCollection {
    /// Up to `count` values of `stream` that pass `filter`, collected for at most `timeout`.
    static func collect<Value: Sendable, Values: AsyncSequence<Value, Never> & Sendable>(
        _ count: Int, from stream: Values, within timeout: Duration = .seconds(30), where filter: @escaping @Sendable (Value) -> Bool = { _ in true }
    ) async -> [Value] {
        await withTaskGroup(of: [Value]?.self) { group in
            group.addTask {
                var values: [Value] = []
                for await value in stream where filter(value) {
                    values.append(value)
                    if values.count == count {
                        break
                    }
                }
                return values
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            var collected: [Value] = []
            for await result in group {
                if let values = result {
                    collected = values
                    group.cancelAll()
                    break
                }
                group.cancelAll()
            }
            return collected
        }
    }
}
