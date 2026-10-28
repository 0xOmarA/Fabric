import FabricCore
import Testing

/// Edge cases L20 must tolerate: the words in comments and strings, a `measure(peer:)` of another API, and suites
/// whose names say nothing about budgets.
// A comment may say phys_footprint, OwnHeap, Stopwatch or SoakBudgetTests.
struct CensusTests {
    @Test func openedConnectionsAreCountedExactly() {
        // Arrange
        let label = "the footprint of a Stopwatch in a string"
        let program = """
            let read = proc_pid_rusage(getpid(), RUSAGE_INFO_V4, &info)
            struct SyncBudgetTests {}
            """
        let title = "\(name("heapInUse")) and \(name("OwnHeap"))"
        // Act
        let measured = ClientMeasurer().measure(peer: 1)
        // Assert
        #expect(label.isEmpty == false && measured == 1 && !program.isEmpty && !title.isEmpty)
    }
}
