import FabricAPI
@testable import FabricPresentation
import Testing

/// How an uploading echo combines the transfer board's counts with the figure its row records (DC 12.3, ES 1.3.8):
/// the row is written when each file starts and ends, the thumbnail goes up before the file, and a count belongs to the
/// attempt it was reported in. Pure values, no store or clock.
@Suite
struct LiveUploadCountsTests {
    /// A file without a thumbnail: the row records 0 of 1,000 bytes and the board counts 400 of the file, so the echo
    /// shows 400 of 1,000.
    @Test func fileCountAddsToARowThatRecordsNothingYet() {
        // Arrange
        var counts = LiveUploadCounts(recorded: UploadBytes(done: 0, total: 1_000))

        // Act
        counts.record(400, of: .original)

        // Assert
        #expect(counts.shown == UploadBytes(done: 400, total: 1_000))
    }

    /// A 200-byte thumbnail went up (its last count is its whole size) and the file's first 300 bytes left before the row
    /// recorded the thumbnail: the echo shows 500 of 1,200.
    @Test func thumbnailAndFileCountsAddBeforeTheRowRecordsTheThumbnail() {
        // Arrange
        var counts = LiveUploadCounts(recorded: UploadBytes(done: 0, total: 1_200))

        // Act
        counts.record(200, of: .thumbnail)
        counts.record(300, of: .original)

        // Assert
        #expect(counts.shown == UploadBytes(done: 500, total: 1_200))
    }

    /// Once the row records the thumbnail's 200 bytes, the thumbnail's own last count is not added again: 200 recorded
    /// and 300 of the file show as 500 of 1,200, not 700.
    @Test func recordedThumbnailIsNotCountedTwice() {
        // Arrange
        var counts = LiveUploadCounts(recorded: UploadBytes(done: 0, total: 1_200))
        counts.record(200, of: .thumbnail)
        counts.record(300, of: .original)

        // Act
        counts.rebase(on: UploadBytes(done: 200, total: 1_200))

        // Assert
        #expect(counts.shown == UploadBytes(done: 500, total: 1_200))
    }

    /// The thumbnail was refused after 150 bytes and skipped, so the row's total falls to the file's 1,000: the skipped
    /// thumbnail's count goes, the echo shows 0 of 1,000, then 300 once the file counts 300.
    @Test func changedTotalDropsTheCountsOfTheEarlierAttempt() {
        // Arrange
        var counts = LiveUploadCounts(recorded: UploadBytes(done: 0, total: 1_200))
        counts.record(150, of: .thumbnail)

        // Act
        counts.rebase(on: UploadBytes(done: 0, total: 1_000))
        let afterSkip = counts.shown
        counts.record(300, of: .original)

        // Assert
        #expect(afterSkip == UploadBytes(done: 0, total: 1_000))
        #expect(counts.shown == UploadBytes(done: 300, total: 1_000))
    }

    /// The uploads restarted for the other upload form (the row goes back from 200 to 0 of 1,200): the earlier attempt's
    /// counts go, so the echo shows 0 until the new attempt counts.
    @Test func rowGoingBackDropsTheCountsOfTheEarlierAttempt() {
        // Arrange
        var counts = LiveUploadCounts(recorded: UploadBytes(done: 200, total: 1_200))
        counts.record(200, of: .thumbnail)
        counts.record(600, of: .original)

        // Act
        counts.rebase(on: UploadBytes(done: 0, total: 1_200))

        // Assert
        #expect(counts.shown == UploadBytes(done: 0, total: 1_200))
    }

    /// A count above the total (a body the wire reported past its size) shows the total.
    @Test func countAboveTheTotalShowsTheTotal() {
        // Arrange
        var counts = LiveUploadCounts(recorded: UploadBytes(done: 0, total: 1_000))

        // Act
        counts.record(1_500, of: .original)

        // Assert
        #expect(counts.shown == UploadBytes(done: 1_000, total: 1_000))
    }
}
