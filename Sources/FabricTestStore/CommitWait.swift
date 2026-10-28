package import FabricCore
package import FabricStore

/// Tells when the work that commits to a store has nothing left to do without a new stimulus, so a wait for a commit
/// can fail at once instead of hanging until the runner's watchdog (docs/TESTING.md 2, CR-W13-28).
///
/// A tracked `Activity` is one: idle means no tracked task is busy and none is parked at an external wait (a request
/// to a real server, a blocking thread), whose answer could still lead to a commit.
package protocol CommitIdleSource: Sendable {
    /// Returns `reached` once the work is idle, or `cancelled` when the calling task is cancelled first.
    func untilIdle() async -> ActivityWaitEnd
}

/// A tracked activity tells when the work it counts is idle.
extension Activity: CommitIdleSource {
    /// `idle()`: no tracked task busy and none waiting on the outside.
    package func untilIdle() async -> ActivityWaitEnd {
        await idle()
    }
}

/// Why `CommitWait.until(feed:idle:_:)` found nothing.
package enum CommitWaitFailure<ReadFailure: Error>: Error {
    /// The idle source reported idle and a read after it still found nothing: no later commit will come.
    case idle
    /// The feed ended (its subscription was released) before the read found anything.
    case feedEnded
    /// The waiting task was cancelled.
    case cancelled
    /// The read itself failed.
    case read(ReadFailure)
}

/// Failures compare equal case by case when their read failures do, so a test can expect one exactly.
extension CommitWaitFailure: Equatable where ReadFailure: Equatable {}

/// The test form of the production commit wait, on the same type so no test sees two `CommitWait`s.
extension CommitWait {
    /// The first non-nil result of `read`, called now and after each commit of `feed`, for tests: unlike
    /// `until(feed:_:)` it fails with `CommitWaitFailure.idle` as soon as `idle` reports that the work stopped and one
    /// more read finds nothing, so a condition that never comes fails the test at once instead of hanging it.
    ///
    /// Commits and idleness are awaited side by side; whichever comes first decides, and the outcome does not depend
    /// on which: the read after idleness sees every commit the work made before it went idle. Call it from an
    /// untracked task (a test body): a tracked caller is busy itself, so its activity never goes idle.
    ///
    /// ```swift
    /// let flow = try await CommitWait.until(feed: writer.feed, idle: time.activity) { try await fixture.flow() }
    /// ```
    package static func until<Value: Sendable, ReadFailure: Error>(
        feed: ChangeFeed, idle: some CommitIdleSource, _ read: @escaping @Sendable () async throws(ReadFailure) -> Value?
    ) async throws(CommitWaitFailure<ReadFailure>) -> Value {
        let subscription = feed.subscribeToEveryCommit()
        let first = await withTrackedTaskGroup(in: .untracked, of: CommitWaitPass<Value, ReadFailure>.self) { group in
            group.addTask("commitWait.reads") { await readsAtEveryCommit(subscription, read) }
            group.addTask("commitWait.idle") {
                switch await idle.untilIdle() {
                case .reached: .idle
                case .cancelled: .cancelled
                }
            }
            let first = await group.next() ?? .cancelled
            group.cancelAll()
            return first
        }
        switch first {
        case .found(let value):
            return value
        case .failed(let failure):
            throw .read(failure)
        case .feedEnded:
            throw .feedEnded
        case .cancelled:
            throw .cancelled
        case .idle:
            return try await lastRead(read)
        }
    }

    /// Reads now and after every wakeup of `subscription` until the read finds a value, fails, or the wakeups end.
    private static func readsAtEveryCommit<Value: Sendable, ReadFailure: Error>(
        _ subscription: ChangeSubscription, _ read: @Sendable () async throws(ReadFailure) -> Value?
    ) async -> CommitWaitPass<Value, ReadFailure> {
        var wakeups = subscription.wakeups.makeAsyncIterator()
        while true {
            _ = subscription.drain()
            do throws(ReadFailure) {
                if let value = try await read() {
                    return .found(value)
                }
            } catch {
                return .failed(error)
            }
            guard await wakeups.next() != nil else {
                return Task.isCancelled ? .cancelled : .feedEnded
            }
        }
    }

    /// The read after the work went idle: its value, or `idle` when there is still none.
    private static func lastRead<Value: Sendable, ReadFailure: Error>(
        _ read: @Sendable () async throws(ReadFailure) -> Value?
    ) async throws(CommitWaitFailure<ReadFailure>) -> Value {
        let value: Value?
        do throws(ReadFailure) {
            value = try await read()
        } catch {
            throw .read(error)
        }
        guard let value else {
            throw .idle
        }
        return value
    }
}

/// How one side of a commit wait ended.
private enum CommitWaitPass<Value: Sendable, ReadFailure: Error>: Sendable {
    /// A read after a commit found the value.
    case found(Value)
    /// A read failed.
    case failed(ReadFailure)
    /// The feed's wakeups ended.
    case feedEnded
    /// The idle source reported idle.
    case idle
    /// The wait was cancelled.
    case cancelled
}
