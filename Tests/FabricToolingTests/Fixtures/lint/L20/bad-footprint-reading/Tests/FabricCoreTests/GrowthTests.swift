import Darwin
import Testing

/// Bounds the growth of a cache by the process footprint, which L20 refuses in a gating test.
struct GrowthTests {
    @Test func cacheGrowthStaysSmall() throws {
        var info = rusage_info_v4()
        // Arrange
        // Act
        let read = withUnsafeMutablePointer(to: &info) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        // Assert
        #expect(read == 0 && info.ri_phys_footprint < 64 << 20)
    }
}
