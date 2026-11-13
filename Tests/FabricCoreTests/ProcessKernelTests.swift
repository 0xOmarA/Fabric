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

    /// This test process's arguments and executable as the kernel gives them are its own.
    @Test func argumentsAndExecutableOfThisProcessAreItsOwn() throws {
        // Arrange
        let pid = getpid()

        // Act
        let arguments = try #require(ProcessKernel.arguments(of: pid))
        let path = try #require(ProcessKernel.executablePath(of: pid))

        // Assert
        #expect(arguments == CommandLine.arguments)
        #expect(path.hasSuffix("/" + (CommandLine.arguments.first?.split(separator: "/").last.map(String.init) ?? "")))
    }

    /// A `KERN_PROCARGS2` answer gives the arguments after the executable's path and its padding, as many as its count
    /// says, without the environment that follows; an answer holding fewer than the count says gives none.
    @Test func procargsAnswersParseToTheirArguments() {
        // Arrange
        let strings = "/Applications/Fabric.app/Contents/MacOS/Fabric\0\0\0\0Fabric\0--fabric-role=agent\0HOME=/Users/x\0"
        let whole: [UInt8] = [2, 0, 0, 0] + Array(strings.utf8)
        let short: [UInt8] = [3, 0, 0, 0] + Array("/bin/x\0\0x\0y\0".utf8)

        // Act
        let parsed = ProcessArguments.parse(whole)
        let cut = ProcessArguments.parse(short)
        let empty = ProcessArguments.parse([UInt8]([1, 0]))

        // Assert
        #expect(parsed == ["Fabric", "--fabric-role=agent"])
        #expect(cut == nil)
        #expect(empty == nil)
    }
}
