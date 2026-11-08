import FabricAppRole
import Testing

/// The window's ordered jobs, which record the composer's moderation commands in the order they were typed.
@MainActor
@Suite
struct OrderedJobsTests {
    /// A job asked for while the one before it is suspended waits until that one returned, so the log reads the first
    /// job's start and end before the second job.
    @Test func aJobStartsOnlyAfterTheOneBeforeItReturned() async {
        // Arrange
        let jobs = OrderedJobs()
        let gate = JobGate()
        let finished = JobGate()
        var log: [String] = []

        // Act
        jobs.run {
            log.append("first started")
            await gate.wait()
            log.append("first ended")
        }
        jobs.run {
            log.append("second")
            finished.open()
        }
        await gate.untilWaiting()
        let whileSuspended = log
        gate.open()
        await finished.untilOpened()

        // Assert
        #expect(whileSuspended == ["first started"])
        #expect(log == ["first started", "first ended", "second"])
    }
}

/// A one-shot gate a job waits at and the test opens, with waits for each side that resume on the other's event.
@MainActor
final class JobGate {
    /// The job waiting at the gate.
    private var waiter: CheckedContinuation<Void, Never>?
    /// The test waiting for a job to arrive.
    private var arrival: CheckedContinuation<Void, Never>?
    /// The test waiting for the gate to open.
    private var opening: CheckedContinuation<Void, Never>?
    /// Whether the gate was opened.
    private var opened = false

    /// Waits until the test opens the gate.
    func wait() async {
        guard !opened else {
            return
        }
        await withCheckedContinuation { continuation in
            waiter = continuation
            arrival?.resume()
            arrival = nil
        }
    }

    /// Returns once a job waits at the gate.
    func untilWaiting() async {
        guard waiter == nil else {
            return
        }
        await withCheckedContinuation { arrival = $0 }
    }

    /// Opens the gate.
    func open() {
        opened = true
        waiter?.resume()
        waiter = nil
        opening?.resume()
        opening = nil
    }

    /// Returns once the gate was opened.
    func untilOpened() async {
        guard !opened else {
            return
        }
        await withCheckedContinuation { opening = $0 }
    }
}
