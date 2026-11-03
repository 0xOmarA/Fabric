internal import Synchronization

/// A one-shot wait whose waker is a tracked task (backbone 3.7, CR-W13-19): the waiting tracked task parks once the wait
/// is registered, and `TrackedResumer` counts it busy again before resuming it.
///
/// It replaces a raw `withCheckedContinuation` in tracked code (lint L23): a raw continuation keeps its task busy, so a
/// manual clock's `advance` would never see quiescence.
///
/// ```swift
/// let reply: Reply = await TrackedContinuation.wait { resumer in pending.append(resumer) }
/// ```
package enum TrackedContinuation {
    /// Parks the calling task until `body`'s resumer is resumed. `body` runs at once, on the calling task, and hands the
    /// resumer to the waker; the task parks only after `body` returns, so the wait is registered before the task stops
    /// counting, and a resumption that comes first (even inside `body`) ends the wait without parking.
    package static func wait<Value: Sendable, Failure: Error>(
        _ body: (TrackedResumer<Value, Failure>) -> Void
    ) async throws(Failure) -> Value {
        try await parked(.tracked, body)
    }

    /// The shared wait of `TrackedContinuation` and `ExternalWait`.
    static func parked<Value: Sendable, Failure: Error>(
        _ origin: WaitOrigin, _ body: (TrackedResumer<Value, Failure>) -> Void
    ) async throws(Failure) -> Value {
        let box = ResumerBox<Value, Failure>()
        let token = ParkToken.current
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<Result<Value, Failure>, Never>) in
            body(TrackedResumer(box: box))
            box.arm(continuation, token: token, origin: origin)
        }
        return try result.get()
    }
}

/// A one-shot wait ended by something outside the tracked tasks (backbone 3.7, CR-W13-19): a URLSession completion, a
/// platform callback, a dedicated thread's answer. The waiting task is idle while it waits and is listed under the
/// snapshot's `external` with `source`; the resumer counts it busy before resuming it, whatever thread it runs on.
///
/// A manual clock's `advance` and `settle` return while an external wait is pending, so a test awaits its effect
/// explicitly.
///
/// ```swift
/// let response = try await ExternalWait.wait(on: "net.exchange") { resumer in
///     session.dataTask(with: request) { data, _, error in resumer.resume(with: Self.result(data, error)) }.resume()
/// }
/// ```
package enum ExternalWait {
    /// Parks the calling task as waiting on `source` until `body`'s resumer is resumed.
    package static func wait<Value: Sendable, Failure: Error>(
        on source: String, _ body: (TrackedResumer<Value, Failure>) -> Void
    ) async throws(Failure) -> Value {
        try await TrackedContinuation.parked(.external(source), body)
    }
}

/// Where a parked wait's wake comes from.
enum WaitOrigin: Sendable {
    /// A tracked task.
    case tracked
    /// The named source outside the tracked tasks.
    case external(String)
}

/// Ends one `TrackedContinuation` or `ExternalWait`: the first resumption wins and later ones return `false`.
package struct TrackedResumer<Value: Sendable, Failure: Error>: Sendable {
    /// The wait's state.
    private let box: ResumerBox<Value, Failure>

    /// A resumer of `box`.
    init(box: ResumerBox<Value, Failure>) {
        self.box = box
    }

    /// Ends the wait with `value`; whether this call ended it.
    @discardableResult
    package func resume(returning value: Value) -> Bool {
        box.resume(.success(value))
    }

    /// Ends the wait by throwing `error`; whether this call ended it.
    @discardableResult
    package func resume(throwing error: Failure) -> Bool {
        box.resume(.failure(error))
    }

    /// Ends the wait with `result`; whether this call ended it.
    @discardableResult
    package func resume(with result: Result<Value, Failure>) -> Bool {
        box.resume(result)
    }

    /// Ends the wait with `value` in two steps: when this returns the waiting task counts busy again, and it runs once
    /// the returned resumption's `run()` is called.
    ///
    /// For a waker that publishes the end of what the task waited on in between: the coordinator's exchange makes its
    /// callers busy, then leaves the in-flight table (the count `settle` awaits falls), then resumes them, so a caller
    /// never reads a count that still includes its exchange and `settle` never sees the count fall while the caller is
    /// still parked (backbone 3.7). A resumption is run exactly once; a later resumption of this resumer does nothing.
    package func claim(returning value: Value) -> ClaimedResumption<Value, Failure> {
        box.claim(.success(value))
    }
}

/// A resumption `TrackedResumer.claim(returning:)` decided: the waiting task already counts busy, and `run()` lets it
/// go on.
package struct ClaimedResumption<Value: Sendable, Failure: Error>: Sendable {
    /// What `run()` does.
    private let pending: ClaimedResume<Value, Failure>

    /// A resumption doing `pending`.
    fileprivate init(_ pending: ClaimedResume<Value, Failure>) {
        self.pending = pending
    }

    /// Resumes the parked task; nothing when the task had not parked yet (it goes on with the value when it arms) or
    /// the wait had ended already.
    package func run() {
        switch pending {
        case .resume(let continuation, let result): continuation.resume(returning: result)
        case .nothing: break
        }
    }
}

/// What a claimed resumption still has to do.
private enum ClaimedResume<Value: Sendable, Failure: Error>: Sendable {
    /// Resume this continuation, parked and already counted busy, with the result.
    case resume(CheckedContinuation<Result<Value, Failure>, Never>, Result<Value, Failure>)
    /// Nothing: the result was stored for a task that has not parked, or the wait had ended.
    case nothing
}

/// One wait's state, shared by the waiting task and its resumer.
final class ResumerBox<Value: Sendable, Failure: Error>: Sendable {
    /// Where the wait stands.
    private let state = Mutex(ResumerState<Value, Failure>.idle)

    /// A wait not armed yet.
    init() {}

    /// Registers the waiting task's continuation and parks it, or ends the wait at once when the resumption came
    /// first.
    func arm(_ continuation: CheckedContinuation<Result<Value, Failure>, Never>, token: ParkToken?, origin: WaitOrigin) {
        let early = state.withLock { state -> Result<Value, Failure>? in
            switch state {
            case .idle:
                state = .waiting(continuation, token)
                switch origin {
                case .tracked:
                    token?.park()
                case .external(let source):
                    token?.park(external: source)
                }
                return nil
            case .resumedEarly(let result):
                state = .ended
                return result
            case .waiting, .ended:
                return nil
            }
        }
        if let early {
            continuation.resume(returning: early)
        }
    }

    /// Ends the wait with `result` unless it has ended: unparks the waiting task now and leaves its resumption to the
    /// caller (`TrackedResumer.claim(returning:)`).
    fileprivate func claim(_ result: Result<Value, Failure>) -> ClaimedResumption<Value, Failure> {
        switch decide(result) {
        case .resume(let continuation): ClaimedResumption(.resume(continuation, result))
        case .recorded, .alreadyEnded: ClaimedResumption(.nothing)
        }
    }

    /// Ends the wait with `result` unless it has ended; unparks the waiting task before resuming it.
    func resume(_ result: Result<Value, Failure>) -> Bool {
        switch decide(result) {
        case .recorded:
            return true
        case .resume(let continuation):
            continuation.resume(returning: result)
            return true
        case .alreadyEnded:
            return false
        }
    }

    /// Ends the wait with `result` under the lock: stored when the task has not parked, the parked task unparked and its
    /// continuation handed back, nothing when the wait had ended.
    private func decide(_ result: Result<Value, Failure>) -> ResumeOutcome<Value, Failure> {
        state.withLock { state -> ResumeOutcome<Value, Failure> in
            switch state {
            case .idle:
                state = .resumedEarly(result)
                return .recorded
            case .waiting(let continuation, let token):
                token?.unpark()
                state = .ended
                return .resume(continuation)
            case .resumedEarly, .ended:
                return .alreadyEnded
            }
        }
    }
}

/// Where one tracked wait stands.
private enum ResumerState<Value: Sendable, Failure: Error> {
    /// Made, the task has not parked and nothing resumed it.
    case idle
    /// The task is parked on the continuation; the token counts it.
    case waiting(CheckedContinuation<Result<Value, Failure>, Never>, ParkToken?)
    /// Resumed before the task parked.
    case resumedEarly(Result<Value, Failure>)
    /// Resumed and handed over.
    case ended
}

/// What one resumption did.
private enum ResumeOutcome<Value: Sendable, Failure: Error> {
    /// Stored for the task, which has not parked yet.
    case recorded
    /// The parked task's continuation, to resume outside the lock.
    case resume(CheckedContinuation<Result<Value, Failure>, Never>)
    /// The wait had already ended.
    case alreadyEnded
}
