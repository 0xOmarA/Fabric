@testable import FabricCore
import Testing

/// The counts behind the debug guard against a loop that logs without waiting (`LogRepeatGuard`): a message trips once
/// it passes the limit within its window, a window starts again at the first emission after it ends, and messages are
/// counted apart. Instants are given, never read from a clock.
struct LogRepeatCounterTests {
    /// Three emissions are allowed within a second; the fourth inside it trips with its count, and so does the fifth.
    @Test func aMessagePastTheLimitWithinItsWindowTrips() {
        // Arrange
        var counter = LogRepeatCounter(limit: 3, window: .seconds(1))
        let start = ContinuousClock.Instant.now

        // Act
        let allowed = (0..<3).map { counter.count("ownership: unreadable", at: start.advanced(by: .milliseconds($0))) }
        let fourth = counter.count("ownership: unreadable", at: start.advanced(by: .milliseconds(900)))
        let fifth = counter.count("ownership: unreadable", at: start.advanced(by: .milliseconds(950)))

        // Assert
        #expect(allowed == [nil, nil, nil])
        #expect(fourth == 4)
        #expect(fifth == 5)
    }

    /// Emissions spread over more than the window never trip: the window starts again at the first one after it ends.
    @Test func emissionsSpreadPastTheWindowNeverTrip() {
        // Arrange
        var counter = LogRepeatCounter(limit: 3, window: .seconds(1))
        let start = ContinuousClock.Instant.now

        // Act
        let counts = (0..<12).map { counter.count("sync: batch applied: …", at: start.advanced(by: .milliseconds(400 * $0))) }

        // Assert
        #expect(counts.allSatisfy { $0 == nil })
    }

    /// Two messages are counted apart: each stays within the limit although together they pass it.
    @Test func messagesAreCountedApart() {
        // Arrange
        var counter = LogRepeatCounter(limit: 3, window: .seconds(1))
        let start = ContinuousClock.Instant.now

        // Act
        let counts = (0..<3).flatMap { index in
            [counter.count("ui: one", at: start.advanced(by: .milliseconds(index))), counter.count("ui: two", at: start.advanced(by: .milliseconds(index)))]
        }

        // Assert
        #expect(counts.allSatisfy { $0 == nil })
    }

    /// Lines that differ only in their numbers are one message, and lines that name different things are not: a retry's
    /// delays collapse, two requests' traces stay apart.
    @Test func linesDifferingOnlyInNumbersShareOneKeyAndTracesStayApart() {
        // Arrange
        let delays = ["12.3", "121.96", "274.5"].map { "reading it again in \($0) seconds" }
        let traces = ["sync done in 4 ms, trace a3f9c1 attempt 1", "sync done in 4 ms, trace b71e0d attempt 1"]

        // Act
        let delayKeys = Set(delays.map { LogRepeatCounter.key(.ownership, $0) })
        let traceKeys = Set(traces.map { LogRepeatCounter.key(.network, $0) })

        // Assert
        #expect(delayKeys == ["ownership: reading it again in # seconds"])
        #expect(traceKeys.count == 2)
    }

    /// This test process is one the guard watches, so a loop that logs without waiting stops it by name; so are SwiftPM's
    /// and Xcode's test runners whatever they load, while the app and the agent are not.
    @Test func theGuardWatchesTestProcessesAndNotTheApp() {
        // Arrange
        let runners = [("swiftpm-testing-helper", [String]()), ("xctest", []), ("helper", ["--test-bundle-path", "/b/FabricCoreTests.xctest"])]

        // Act
        let watched = runners.map { LogRepeatGuard.testProcess(named: $0.0, arguments: $0.1, bundles: []) }
        let app = LogRepeatGuard.testProcess(named: "Fabric", arguments: ["/Applications/Fabric.app/Contents/MacOS/Fabric"], bundles: ["/Applications/Fabric.app"])

        // Assert
        #expect(LogRepeatGuard.watching)
        #expect(watched == [true, true, true])
        #expect(!app)
    }
}
