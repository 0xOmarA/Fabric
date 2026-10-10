import FabricCore
import Foundation
import OSLog
import Testing

/// The process log reader the malformed-event tests count lines with: a repeated read of one entry counts once, and
/// two real log calls of the same text still count twice, so a test that expects one line still fails when the code
/// logs twice.
@Suite(.timeLimit(.minutes(1)))
struct ProcessLogTests {
    /// The log store returned one entry twice between two other entries: the reader keeps it once, in its place.
    @Test func aRepeatedReadOfOneEntryCountsOnce() {
        // Arrange
        let date = Date(timeIntervalSinceReferenceDate: 812_345_678.25)
        let before = ProcessLogEntry(date: date, thread: 7, message: "before")
        let line = ProcessLogEntry(date: date.addingTimeInterval(0.001), thread: 7, message: "malformed timeline events")
        let after = ProcessLogEntry(date: date.addingTimeInterval(0.002), thread: 9, message: "after")

        // Act
        let entries = ProcessLog.distinct([before, line, line, after, line])

        // Assert
        #expect(entries == [before, line, after])
    }

    /// The same thread logs the same text twice in a row: the store holds two entries with their own timestamps, and
    /// the reader returns both.
    @Test func twoLogCallsOfTheSameTextCountTwice() throws {
        // Arrange
        let start = Date().addingTimeInterval(-1)
        let text = "process log probe \(UUID().uuidString)"

        // Act
        Log.sync.error("\(text, privacy: .public)")
        Log.sync.error("\(text, privacy: .public)")
        let lines = try ProcessLog.errors(on: .sync, since: start).filter { $0 == text }

        // Assert
        #expect(lines == [text, text])
    }
}
