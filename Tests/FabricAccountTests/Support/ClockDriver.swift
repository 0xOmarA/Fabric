import FabricCore
import FabricTestTime
import Synchronization

/// Drives an operation on a manual clock by its own schedule: the operation runs as a tracked task, and each time
/// everything settles with it still running and asleep, the driver records how far ahead the next wake is and moves
/// the clock there, until the operation ends. A test then asserts the pauses it saw instead of walking a counted list
/// of advances, which hangs when the code waits once more and passes early when it waits once less. An operation that
/// waits on nothing the clock can end, or sleeps more than `bound` times, is cancelled, so the test ends and its
/// assertions fail.
enum ClockDriver {
    /// The value of `operation` run on `time`, and the pauses it took, in order.
    static func run<Value: Sendable>(
        on time: ManualTimeSource, bound: Int = 50, _ operation: @escaping @Sendable () async -> Value
    ) async -> (value: Value, pauses: [Duration]) {
        let ended = Mutex(false)
        let task = time.activity.root("test.clockDriver") { () async -> Value in
            let value = await operation()
            ended.withLock { $0 = true }
            return value
        }
        var pauses: [Duration] = []
        while true {
            await time.settle()
            if ended.withLock({ $0 }) {
                break
            }
            guard let next = time.nextDeadline, pauses.count < bound else {
                task.cancel()
                break
            }
            pauses.append(next.after)
            await time.advance(by: next.after)
        }
        return (await task.value, pauses)
    }
}
