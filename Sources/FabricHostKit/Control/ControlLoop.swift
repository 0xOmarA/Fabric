internal import Synchronization
internal import FabricCore
internal import FabricTestTime

/// A line stays live until its answer is ready to write. Completed children leave the group immediately.
final class ControlLoop: Sendable {
    private let lines = Atomic<Int>(0)
    /// Lines whose answer was written, with the waits for a number of them.
    private let answers = CountWaiters()

    /// Lines read whose answer is not about to be written yet.
    var live: Int {
        lines.load(ordering: .relaxed)
    }

    /// Lines whose answer was written.
    var answered: Int {
        answers.count
    }

    /// Returns `.reached` once at least `count` answers were written (at once when they already did), or `.cancelled` when
    /// the calling task is cancelled first. A tracked wait (backbone 3.7).
    @discardableResult
    func untilAnswered(_ count: Int) async -> CountWait {
        await answers.wait(atLeast: count)
    }

    /// Hands every non-empty line of `lines` to `handle` in a child task of its own, until the sequence ends or fails;
    /// returns once every answer was written. `handle` carries the line out and returns the writing of its answer,
    /// which the loop calls once the line stopped counting.
    func run<Lines: AsyncSequence>(lines input: Lines, handle: @escaping @Sendable (String) async -> @Sendable () -> Void) async
    where Lines.Element == String {
        let answers = answers
        await withTrackedDiscardingTaskGroup(in: Activity.current) { group in
            do {
                for try await line in input where !line.isEmpty {
                    lines.add(1, ordering: .relaxed)
                    group.addTask("host.controlLine") {
                        let writeAnswer = await handle(line)
                        self.lines.subtract(1, ordering: .relaxed)
                        writeAnswer()
                        answers.increment()
                    }
                }
            } catch {
                return
            }
        }
    }
}
