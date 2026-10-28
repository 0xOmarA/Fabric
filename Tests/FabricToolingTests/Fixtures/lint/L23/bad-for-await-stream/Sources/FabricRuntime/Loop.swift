/// Reads the wakeups of a plain stream.
func drain() async {
    let (wakeups, feed) = AsyncStream<Void>.makeStream()
    feed.finish()
    for await _ in wakeups {}
    for await _ in AsyncStream<Void> { $0.finish() } {}
}
