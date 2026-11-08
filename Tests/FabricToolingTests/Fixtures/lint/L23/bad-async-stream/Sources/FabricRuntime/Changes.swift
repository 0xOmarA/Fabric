/// Feeds the change loop.
final class Changes: Sendable {
    /// The stream the loop reads.
    let stream: AsyncStream<Int>
    /// Feeds `stream`; the producer's side is not a wait.
    let feed: AsyncStream<Int>.Continuation
    /// Feeds the failing stream.
    let failures: AsyncThrowingStream<Result<Int, any Error>, any Error>.Continuation

    /// A new pair.
    init() {
        (stream, feed) = AsyncStream.makeStream(of: Int.self)
        failures = AsyncThrowingStream<Result<Int, any Error>, any Error>.makeStream().continuation
    }

    /// Applies every change.
    func run() async {
        for await change in stream { _ = change }
    }

    /// One more stream, made by its build closure.
    func ticks() -> AsyncThrowingStream<Int, any Error> {
        AsyncThrowingStream { $0.finish() }
    }
}
