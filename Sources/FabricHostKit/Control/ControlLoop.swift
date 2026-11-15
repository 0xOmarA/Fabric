internal import FabricCore
internal import FabricTestTime

/// The host's control-line loop (PN 4.4, BB CR-W13-14): every line is handled in its own child task so a slow command
/// never holds back the next one, and every line is counted twice: live from its read until its answer is about to be
/// written, and answered once it was written.
///
/// A line stops counting before its answer is written, never after: a test that reads the census as its next line,
/// once the answer of the line before arrived, must not find that line still counted. When the count closed after the
/// write, the census read in between saw the earlier line on a loaded Mac (the writing thread preempted between the
/// write and the decrement), and `AgentAccessConnectionCountTests` read `host.controlLines` one higher or lower than
/// its baseline in about two whole system runs of five (2026-11-15).
///
/// The group is a discarding one: a child that has ended is freed at once. It is a tracked group of the caller's activity
/// (backbone 3.7): the host reads its control lines from an untracked task, so the children are plain tasks as before. A
/// plain task group keeps every ended child until it is awaited, and this loop never awaits one, so each line left about
/// 2.9 KB of live heap behind for the host's whole life, which PN-S28c's two-hour soak read as time-driven growth.
///
/// - `live` is the census's `host.controlLines` (backbone 6.4, CR-W13-70): a test reads it as an exact difference
///   between two census snapshots, with no heap reading.
/// - `answered` counts the answers written, and `untilAnswered(_:)` waits for a number of them on the event of
///   the last one, so a test that fed N lines waits for their answers and then reads `live` without a clock.
///
/// ```swift
/// let loop = ControlLoop(census: census)
/// await loop.run(lines: FileHandle.standardInput.bytes.lines) { line in await controller.reply(to: line) }
/// await loop.untilAnswered(4_000)   // in a test that fed 4,000 lines
/// #expect(loop.live == 0)
/// ```
final class ControlLoop: Sendable {
    /// Lines read whose answer is not about to be written yet: the census's `host.controlLines`.
    private let lines: LiveCounter
    /// Lines whose answer was written, with the waits for a number of them.
    private let answers = CountWaiters()

    /// A loop whose live lines count in `census`: the composition's.
    init(census: ResourceCensus) {
        lines = census.counter(CensusName("host.controlLines"))
    }

    /// Lines read whose answer is not about to be written yet.
    var live: Int {
        lines.current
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
        let live = lines
        let answers = answers
        await withTrackedDiscardingTaskGroup(in: Activity.current) { group in
            do {
                for try await line in input where !line.isEmpty {
                    live.opened()
                    group.addTask("host.controlLine") {
                        let writeAnswer = await handle(line)
                        live.closed()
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
