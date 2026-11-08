/// FabricBench times scenarios for its reports.
enum Timing {
    /// A reading.
    static func read() -> Int { Stopwatch.start().elapsed().milliseconds > 0 ? 1 : 0 }
}
