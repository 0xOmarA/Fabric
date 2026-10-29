import Darwin
import Testing

/// A report suite: its file is named after a *ReportTests suite, so it may read the footprint and time itself.
struct IdleFootprintReportTests {
    @Test func idleFootprintIsReported() {
        // Arrange
        var info = rusage_info_v4()
        // Act
        _ = withUnsafeMutablePointer(to: &info) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        // Assert
        #expect(info.ri_phys_footprint > 0)
    }
}
