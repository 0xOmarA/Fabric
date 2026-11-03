internal import FabricCore

/// A call's deadline (agent access 5.3, 5.9 step 12): the body runs as a child task beside a timer on the injected
/// clock, and whichever ends first answers, so a body that does not return in time answers the deadline's error
/// instead of hanging. The body sees Swift cancellation at its next `await`.
enum CallDeadline {
    /// Runs `body`, or answers `onDeadline` once `duration` passes on `time`'s continuous clock.
    static func run<Result: Sendable>(
        _ duration: Duration, time: TimeSource, onDeadline: ToolError, _ body: @escaping @Sendable () async throws(ToolError) -> Result
    ) async throws(ToolError) -> Result {
        let outcome = await withTrackedTaskGroup(in: time.activity, of: DeadlineOutcome<Result>.self) { group in
            group.addTask("access.call.body") {
                do throws(ToolError) {
                    return .finished(try await body())
                } catch {
                    return .failed(error)
                }
            }
            group.addTask("access.call.deadline") {
                do {
                    try await time.continuous.sleep(for: duration)
                    return .deadline
                } catch {
                    return .timerCancelled
                }
            }
            while let next = await group.next() {
                switch next {
                case .finished, .failed, .deadline:
                    group.cancelAll()
                    return next
                case .timerCancelled:
                    continue
                }
            }
            return .deadline
        }
        switch outcome {
        case .finished(let result): return result
        case .failed(let error): throw error
        case .deadline, .timerCancelled: throw onDeadline
        }
    }
}

/// How the race of a body and its timer ended.
private enum DeadlineOutcome<Result: Sendable>: Sendable {
    /// The body returned.
    case finished(Result)
    /// The body threw.
    case failed(ToolError)
    /// The timer fired first.
    case deadline
    /// The timer was cancelled (the call was cancelled, or the body already answered).
    case timerCancelled
}
