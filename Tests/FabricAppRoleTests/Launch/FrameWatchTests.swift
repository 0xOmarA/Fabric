import FabricAppRole
import FabricCore
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Row I2's frame time (`FrameWatch`): what a watch counts of the intervals between refreshes of a window's display,
/// and that only a suite bundle asked for `FABRIC_SUITE_FRAMES=watched` gets a watch.
struct FrameWatchTests {
    /// At 120 Hz, refreshes one period apart are on time; one interval of three periods (25 ms) is late and over the
    /// 16.7 ms budget; the line gives every figure as a whole number.
    @Test func aRefreshTheMainThreadMissedIsLateAndOverTheBudget() {
        // Arrange
        let period = 1.0 / 120.0
        var tally = FrameTally()

        // Act
        for _ in 0..<10 {
            tally.record(interval: period, period: period)
        }
        tally.record(interval: 0.025, period: period)
        let line = tally.line(seconds: 2, period: period)

        // Assert
        #expect(line == FrameWatchLine(intervals: 11, late: 1, overBudget: 1, longestMicroseconds: 25_000, periodMicroseconds: 8_333, spanMilliseconds: 2_000))
    }

    /// At 60 Hz an on-time refresh is one 16.7 ms period: neither late nor over the budget; a skipped refresh (two
    /// periods) is both. At 120 Hz two periods (16.7 ms) are late and still within the budget.
    @Test func lateIsMeasuredInTheDisplaysPeriodAndTheBudgetInMilliseconds() {
        // Arrange
        var sixty = FrameTally()
        var oneTwenty = FrameTally()

        // Act
        sixty.record(interval: 1.0 / 60.0, period: 1.0 / 60.0)
        sixty.record(interval: 2.0 / 60.0, period: 1.0 / 60.0)
        oneTwenty.record(interval: 2.0 / 120.0, period: 1.0 / 120.0)

        // Assert
        #expect((sixty.late, sixty.overBudget) == (1, 1))
        #expect((oneTwenty.late, oneTwenty.overBudget) == (1, 0))
    }

    /// Only a suite bundle takes `watched`, exactly spelled; it keeps the display link and adds the watch.
    @Test @MainActor func onlyASuiteBundleAskingForItGetsTheWatchedDisplayLink() throws {
        // Arrange
        let watched = [SuiteFramesChoice.variable: "watched", "FABRIC_DATA_ROOT": "/Volumes/Scratch/suite/root", "FABRIC_KEYCHAIN_RUN": "suite"]
        let near = watched.merging([SuiteFramesChoice.variable: "Watched"]) { _, new in new }

        // Act
        let production = try AppLaunchOptions.read(bundle: Bundle(for: WatchBundleMarker.self), arguments: ["Fabric"], environment: watched, benchmarks: .included)
        let suite = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: watched, benchmarks: .excluded)
        let other = try AppLaunchOptions.suite(arguments: ["Fabric"], environment: near, benchmarks: .excluded)
        let sources = suite.frames.sources(time: ManualTimeSource().timeSource)

        // Assert
        #expect(production.frames == .display)
        #expect(suite.frames == .watchedDisplay)
        #expect(other.frames == .display)
        #expect(sources is WatchedDisplayLinkFrames)
    }
}

/// A class of the test bundle, which is not a suite bundle: its `Bundle` stands for a production one.
private final class WatchBundleMarker {}
