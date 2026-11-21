import AppKit
import FabricAPI
import FabricCore
import FabricMedia
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

@testable import FabricUI

/// A link preview that failed for a reason that may pass (ES 1.5.8): the row asks again after 2 s, 4 s, 8 s and so on of
/// the timeline's clock, capped at 600 s, while it is within one screen of the viewport, and a row that came due away
/// from it asks when it comes back. Before the fix a row recorded itself as shown with no card whatever the outcome and
/// never asked again while the timeline lived.
///
/// No test here waits on a retry it has not seen waiting: each first checks `retriesWaiting` and fails with a sentence
/// when the failed ask left none, and after moving the clock it waits for the retry's task to end and checks the ask
/// it made, so a retry that never comes fails at once instead of hanging.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LinkPreviewRetryTests {
    /// The server's preview fetch of the newest message's link fails once with a 502. Nothing is asked before 2 s; at
    /// 2 s the row asks again, the server answers, and the card shows.
    @Test func aPreviewThatFailedOnceIsAskedAgainAfterTwoSecondsAndShows() async throws {
        // Arrange
        let scene = try await PreviewScene.make(LinkPreviewTimelineTests.messages(10, links: [9])) {
            $0.fail("https://example.com/9", times: 1, with: .unavailable(.network(.serverUnavailable(status: 502))))
        }
        let row = TimelineRowID.item(.event(try EventId("$m9")))
        await scene.previews.untilSettled()
        let cardsAfterTheFailure = scene.previews.cards(for: row).count
        try #require(scene.previews.retriesWaiting == 1, "the failed preview left no retry waiting on the timeline's clock")
        await scene.time.continuous.sleepers(atLeast: 1)

        // Act
        await scene.time.continuous.advance(by: .seconds(2) - .milliseconds(1))
        let askedBeforeTheBackoff = scene.source.asked.count
        await scene.time.continuous.advance(by: .milliseconds(1))
        await scene.previews.untilRetries(atMost: 0)
        await scene.previews.untilSettled()
        try #require(scene.source.asked.count == 2, "the retry's backoff passed with the message on screen and it asked nothing")
        let cards = scene.previews.cards(for: row).count

        // Assert
        #expect(cardsAfterTheFailure == 0)
        #expect(askedBeforeTheBackoff == 1)
        #expect(scene.source.asked == ["https://example.com/9", "https://example.com/9"])
        #expect(cards == 1)
        #expect(scene.previews.statistics.retries == 1)
        scene.close()
    }

    /// The preview of a message read and scrolled away from fails with a timeout. Its backoff passes while the message
    /// is far from the viewport: nothing is asked. Scrolled back to it, the row asks at once and the card shows.
    @Test func aRowAwayFromTheViewportAsksOnlyWhenItComesBack() async throws {
        // Arrange
        let scene = try await PreviewScene.make(LinkPreviewTimelineTests.messages(90, links: [9])) {
            $0.fail("https://example.com/9", times: 1, with: .unavailable(.network(.outcomeUnknown(.timedOutAfterSend))))
        }
        let timeline = scene.window.timeline
        let id = TimelineRowID.item(.event(try EventId("$m9")))
        let index = try #require(timeline.index(of: id))
        scene.scroll(toY: timeline.table.rect(ofRow: index).minY)
        await scene.previews.untilSettled()
        try #require(scene.source.asked.count == 1, "the message scrolled on screen and asked nothing")
        try #require(scene.previews.retriesWaiting == 1, "the failed preview left no retry waiting on the timeline's clock")
        scene.scroll(toY: timeline.table.bounds.maxY)
        await scene.time.continuous.sleepers(atLeast: 1)

        // Act
        await scene.time.continuous.advance(by: .seconds(2))
        await scene.previews.untilRetries(atMost: 0)
        let askedWhileAway = scene.source.asked.count
        scene.scroll(toY: timeline.table.rect(ofRow: index).minY)
        await scene.previews.untilSettled()
        try #require(scene.source.asked.count == 2, "the message came back on screen with its retry due and asked nothing")
        let cards = scene.previews.cards(for: id).count

        // Assert
        #expect(askedWhileAway == 1)
        #expect(scene.source.asked.count == 2)
        #expect(cards == 1)
        scene.close()
    }

    /// The newest message's preview fails with a 502 every time for 50 minutes: the row asks 2 s, 4 s, 8 s ... 512 s
    /// apart, then every 600 s, never more often.
    @Test func aPreviewThatKeepsFailingIsAskedAtTheGrowingPaceCappedAtTenMinutes() async throws {
        // Arrange
        let scene = try await PreviewScene.make(LinkPreviewTimelineTests.messages(10, links: [9])) {
            $0.fail("https://example.com/9", times: Int.max, with: .unavailable(.network(.serverUnavailable(status: 502))))
        }
        await scene.previews.untilSettled()

        // Act
        for asked in 2...13 {
            try #require(scene.previews.retriesWaiting == 1, "ask \(asked - 1) failed and left no retry waiting")
            await scene.time.continuous.sleepers(atLeast: 1)
            let next = try #require(scene.time.nextDeadline, "no retry waits on the clock before ask \(asked)")
            await scene.time.continuous.advance(by: next.after)
            await scene.previews.untilRetries(atMost: 0)
            await scene.previews.untilSettled()
            try #require(scene.source.asked.count == asked, "the retry before ask \(asked) passed and asked nothing")
        }
        let times = scene.source.askedAt
        let gaps = zip(times.dropFirst(), times).map { $0 - $1 }

        // Assert
        let expected: [Duration] = [2, 4, 8, 16, 32, 64, 128, 256, 512, 600, 600, 600].map { .seconds($0) }
        #expect(gaps == expected)
        scene.close()
    }
    /// A three-link row keeps its card and reading anchor as one link resolves
    /// and the other returns no card. Only the previously failed links are retried.
    @Test func retryKeepsTheShownCardAndOnlyReadsTheFailedLinks() async throws {
        // Arrange
        let kept = "https://example.com/kept"
        let recovers = "https://example.com/recovers"
        let empty = "https://example.com/empty"
        let message = ListsMessage(
            "$m18", in: LinkPreviewTimelineTests.room, body: "\(kept) \(recovers) \(empty)", at: 1_700_000_118_000)
        let messages = LinkPreviewTimelineTests.messages(18, links: []) + [message] + LinkPreviewTimelineTests.messages(70, from: 19, links: [])
        let scene = try await PreviewScene.make(messages, answers: [
            kept: Self.preview(kept), recovers: Self.preview(recovers),
        ]) { source in
            source.fail(recovers, times: 1, with: .unavailable(.network(.serverUnavailable(status: 502))))
            source.fail(empty, times: 1, with: .unavailable(.network(.serverUnavailable(status: 502))))
        }
        defer { scene.source.release(); scene.close() }
        let timeline = scene.window.timeline
        let row = TimelineRowID.item(.event(try EventId("$m18")))
        let index = try #require(timeline.index(of: row))
        scene.scroll(toY: timeline.table.rect(ofRow: index).minY)
        await scene.previews.untilSettled()
        try #require(scene.previews.retriesWaiting == 1)
        await scene.time.continuous.sleepers(atLeast: 1)
        let shown = scene.previews.cards(for: row).map { $0.url.text }
        let shownHeight = timeline.table.rect(ofRow: index).height
        let updates = timeline.statistics.previewUpdates
        let reader = try #require(timeline.index(of: .item(.event(try EventId("$m20")))))
        scene.scroll(toY: timeline.table.rect(ofRow: reader).minY + 1)
        let before = scene.reading()
        scene.source.holding = true

        // Act
        await scene.time.continuous.advance(by: .seconds(2))
        await scene.previews.untilRetries(atMost: 0)
        await scene.window.run { scene.source.asked.count >= 4 }
        let held = scene.previews.cards(for: row).map { $0.url.text }
        let heldHeight = timeline.table.rect(ofRow: index).height
        let heldUpdates = timeline.statistics.previewUpdates
        scene.source.release()
        await scene.previews.untilSettled()
        scene.window.layout()
        let after = scene.reading()

        // Assert
        #expect(shown == [kept])
        #expect(held == shown)
        #expect(heldHeight == shownHeight)
        #expect(heldUpdates == updates)
        #expect(scene.source.asked == [kept, recovers, empty, recovers, empty])
        #expect(scene.previews.cards(for: row).map { $0.url.text } == [kept, recovers])
        #expect(timeline.statistics.previewUpdates == updates + 1)
        #expect(before.row == after.row)
        #expect(abs(before.offset - after.offset) < 0.5)
    }

    /// A fetch with visible preview content for the requested link.
    private static func preview(_ text: String) -> LinkPreviewOutcome {
        guard let url = try? PreviewURL(text),
            let preview = LinkPreview(url: url, body: Data(#"{"og:title":"Page with content"}"#.utf8))
        else { return .unavailable(.empty) }
        return .preview(preview)
    }

}
