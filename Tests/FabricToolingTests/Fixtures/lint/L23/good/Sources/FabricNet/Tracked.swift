import Foundation

/// Tracked work: tracked groups, streams and continuations, and the producer side of a plain stream's type.
func tracked(_ feed: AsyncStream<Int>.Continuation, _ other: AsyncThrowingStream<Int, any Error>.Continuation) async {
    await withTrackedTaskGroup(of: Void.self) { group in group.addTask {} }
    await withTrackedDiscardingTaskGroup { group in group.addTask {} }
    let changes = TrackedStream<Int>.makeStream()
    changes.continuation.finish()
    for await _ in changes.stream {}
    let value: Int = await TrackedContinuation.wait { resumer in _ = resumer.resume(returning: 1) }
    _ = value
    // withCheckedContinuation, async let and AsyncStream in a comment are not code.
    /* withTaskGroup(of: Void.self) { _ in } in a block comment either */
    let text = "withUnsafeContinuation async let AsyncStream asyncAfter( addObserver("
    _ = text
    let block = """
        DispatchQueue.main.asyncAfter(deadline: .now()) {}
        await withCheckedContinuation { _ in }
        """
    _ = block
    let asyncLetters = "async" + "let"
    _ = asyncLetters
}

/// A request whose completion is declared external, in the argument list and in the trailing closure.
func exchange(_ session: URLSession, _ request: URLRequest) async -> Data? {
    let first: Data? = await ExternalWait.wait(on: "net.exchange") { resumer in
        session.dataTask(with: request) { data, _, _ in
            _ = resumer.resume(returning: data)
        }.resume()
    }
    let second: Void = await ExternalWait.wait(
        on: "platform.later",
        { resumer in DispatchQueue.main.asyncAfter(deadline: .now() + 1) { _ = resumer.resume(returning: ()) } }
    )
    _ = second
    return first
}

/// Names that only look like the forbidden ones.
func lookalikes() {
    let withTaskGroupCount = 1
    let myAsyncStream = 2
    let opened = NSWorkspace.shared.open(URL(filePath: "/"))
    _ = (withTaskGroupCount, myAsyncStream, opened)
}

/// A driver command named like the workspace call.
enum Command {
    case openApplication(path: String)
}
