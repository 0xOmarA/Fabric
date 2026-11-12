import Darwin
@testable import FabricCore
import Testing

/// FabricCore's reading of the kernel's process table (`ProcessKernel.record(of:)`, the package's one
/// `proc_pidinfo` call, BB 1.6): the record of a process that runs, none for a pid no process has, and the run state
/// each `pbi_status` names.
struct ProcessKernelTests {
    /// This test process's record names its real parent and a start time, and says it runs.
    @Test func recordOfThisProcessNamesItsParentAndSaysItRuns() throws {
        // Arrange
        let pid = getpid()

        // Act
        let record = try #require(ProcessKernel.record(of: pid))

        // Assert
        #expect(record.parent == getppid())
        #expect(record.state == .live)
        #expect(record.startSeconds > 1_700_000_000)
        #expect(record.startMicroseconds < 1_000_000)
    }

    /// A pid above any the kernel hands out has no record.
    @Test func recordOfAPidNoProcessHasIsAbsent() {
        // Arrange
        let pid = Int32.max

        // Act
        let record = ProcessKernel.record(of: pid)

        // Assert
        #expect(record == nil)
    }

    /// A stopped process is `stopped`, a zombie `exited`, and one being created, running or sleeping `live`.
    @Test func eachKernelStatusNamesItsRunState() {
        // Arrange
        let statuses = [SIDL, SRUN, SSLEEP, SSTOP, SZOMB].map { UInt32($0) }

        // Act
        let states = statuses.map { KernelProcessState(status: $0) }

        // Assert
        #expect(states == [.live, .live, .live, .stopped, .exited])
    }
}
