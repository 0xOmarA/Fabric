/// Waits on a plain stream until its clock package converts it.
func waitOnStream() async {
    let (stream, feed) = AsyncStream<Void>.makeStream()
    feed.finish()
    for await _ in stream {}
    await withTaskGroup(of: Void.self) { _ in }
}
