/// Collecting values from an `AsyncStream` or a `TrackedStream`: the collection ends after `count` values or when the
/// stream ends, and returns what arrived. It waits on the stream's events only (no deadline, lint L17 and L19): every
/// caller collects values its own step makes certain to arrive, and a value that never comes is the runner's
/// watchdog's to report, which names the waiting test.
enum StreamCollection {
    /// The first `count` values of `stream` that pass `filter`, or fewer when the stream ends first.
    static func collect<Value: Sendable, Values: AsyncSequence<Value, Never> & Sendable>(
        _ count: Int, from stream: Values, where filter: @escaping @Sendable (Value) -> Bool = { _ in true }
    ) async -> [Value] {
        var values: [Value] = []
        guard count > 0 else {
            return values
        }
        for await value in stream where filter(value) {
            values.append(value)
            if values.count == count {
                break
            }
        }
        return values
    }
}
