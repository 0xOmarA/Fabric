// The log repeat guard and counter exist only in debug builds.
#if DEBUG
@testable import FabricCore
import Foundation
import Testing

/// The counts behind the debug guard against a loop that logs without waiting (`LogRepeatGuard`): a message trips once
/// it passes the limit within its window, a window starts again at the first emission after it ends, and messages are
/// counted apart. Instants are given, never read from a clock.
struct LogRepeatCounterTests {
    /// Three emissions are allowed within a second; the fourth inside it trips with its count, and so does the fifth.
    @Test func aMessagePastTheLimitWithinItsWindowTrips() {
        // Arrange
        var counter = LogRepeatCounter(limit: 3, window: .seconds(1))

        // Act
        let allowed = (0..<3).map { counter.count("ownership: unreadable", at: .milliseconds($0)) }
        let fourth = counter.count("ownership: unreadable", at: .milliseconds(900))
        let fifth = counter.count("ownership: unreadable", at: .milliseconds(950))

        // Assert
        #expect(allowed == [nil, nil, nil])
        #expect(fourth == 4)
        #expect(fifth == 5)
    }

    /// Emissions spread over more than the window never trip: the window starts again at the first one after it ends.
    @Test func emissionsSpreadPastTheWindowNeverTrip() {
        // Arrange
        var counter = LogRepeatCounter(limit: 3, window: .seconds(1))

        // Act
        let counts = (0..<12).map { counter.count("sync: batch applied: …", at: .milliseconds(400 * $0)) }

        // Assert
        #expect(counts.allSatisfy { $0 == nil })
    }

    /// Two messages are counted apart: each stays within the limit although together they pass it.
    @Test func messagesAreCountedApart() {
        // Arrange
        var counter = LogRepeatCounter(limit: 3, window: .seconds(1))

        // Act
        let counts = (0..<3).flatMap { index in
            [counter.count("ui: one", at: .milliseconds(index)), counter.count("ui: two", at: .milliseconds(index))]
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

    /// The guard's report reaches a standard error that has a reader, and a standard error nobody can write to (the
    /// runner of a cancelled run gone) is noted as not written rather than raised: the raise aborted a test process with
    /// a crash report on 2026-11-15 instead of its exit with status 70. A descriptor open only for reading stands for it,
    /// so no pipe signal is involved.
    @Test func theReportIsWrittenWhereItCanBeAndOnlyNotedWhereItCannot() throws {
        // Arrange
        let pipe = Pipe()
        let unwritable = try #require(FileHandle(forReadingAtPath: "/dev/null"))
        defer { try? unwritable.close() }

        // Act
        let written = LogRepeatGuard.write("a log message repeated 5001 times\n", to: pipe.fileHandleForWriting)
        try pipe.fileHandleForWriting.close()
        let read = String(decoding: try pipe.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        let refused = LogRepeatGuard.write("a log message repeated 5001 times\n", to: unwritable)

        // Assert
        #expect(written && read == "a log message repeated 5001 times\n")
        #expect(!refused)
    }
}
#endif
