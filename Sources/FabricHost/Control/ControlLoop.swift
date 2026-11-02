internal import FabricCore

/// The host's control-line loop (PN 4.4, BB CR-W13-14): every line is handled in its own child task so a slow command
/// never holds back the next one.
///
/// The group is a discarding one: a child that has ended is freed at once. It is a tracked group of the caller's activity
/// (backbone 3.7): the host reads its control lines from an untracked task, so the children are plain tasks as before. A plain task group keeps every ended child
/// until it is awaited, and this loop never awaits one, so each line left about 2.9 KB of live heap behind for the
/// host's whole life, which PN-S28c's two-hour soak read as time-driven growth. Each line counts in the census's
/// `host.controlLines` (backbone 6.4, CR-W13-70) from the moment it is read until its handler returns, so a test feeds
/// N lines, waits for their answers and asserts the count is back where it started, with no heap reading.
///
/// ```swift
/// await ControlLoop.run(lines: FileHandle.standardInput.bytes.lines, census: census) { line in
///     await controller.handle(line: line)
/// }
/// ```
enum ControlLoop {
    /// Hands every non-empty line of `lines` to `handle` in a child task of its own, until the sequence ends or fails;
    /// returns once every handler has returned.
    static func run<Lines: AsyncSequence>(
        lines: Lines, census: ResourceCensus, handle: @escaping @Sendable (String) async -> Void
    ) async where Lines.Element == String {
        let live = census.counter(CensusName("host.controlLines"))
        await withTrackedDiscardingTaskGroup(in: Activity.current) { group in
            do {
                for try await line in lines where !line.isEmpty {
                    live.opened()
                    group.addTask("host.controlLine") {
                        await handle(line)
                        live.closed()
                    }
                }
            } catch {
                return
            }
        }
    }
}
