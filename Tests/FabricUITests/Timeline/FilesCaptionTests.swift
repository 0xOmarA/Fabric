import AppKit
import FabricComponents
import FabricCore
import FabricProtocol
import FabricStore
import FabricStrings
import FabricSync
import FabricTestViews
import FabricUI
import Foundation
import Testing

@testable import FabricPresentation

/// Delivery should not take extra space that disappears after upload.
@MainActor
struct FilesCaptionTests {
    @Test func progressTakesTheDetailSlotInEveryFileCard() throws {
        let phases: [OutgoingPhase] = [.queued, .uploading(done: 10, total: 100), .sending, .sent(try EventId("$sent:example.org"))]
        let files = try phases.map { try Self.echo(.file, phase: $0) }
        let heights = files.map { TimelineRowMetrics.height(of: $0, textHeight: 18, textWidth: 600) }
        let details = files.map { row in Self.drawing(of: row).lines.filter { $0.style == .fileName }.map(\.text) }
        let top = TimelineRowMetrics.contentTop(of: files[0], textWidth: 600)
        let normal = top + TimelineRowMetrics.mediaAbove + TimelineRowMetrics.fileCardHeight + TimelineRowMetrics.runBottom
        let progress = L10n.timelineUploadingProgress(percent: 0.1.formatted(.percent.precision(.fractionLength(0))))

        #expect(heights.allSatisfy { $0 == normal })
        #expect(details == [[L10n.timelineSending()], [progress], [L10n.timelineSending()], ["PDF"]])
    }

    @Test func thePictureKeepsItsNameLineForProgress() throws {
        let picture = try Self.echo(.visual(DeclaredSize.valid(try PixelSize(width: 1600, height: 1200))), phase: .sending)
        let caption = try #require(Self.drawing(of: picture).lines.first { $0.style == .fileName && $0.text == L10n.timelineSending() })
        let heights = [18.0, 44.0].map { TimelineRowMetrics.height(of: picture, textHeight: $0, textWidth: 600) }

        #expect(caption.frame.minX == TimelineRowMetrics.textLeading && caption.frame.height == TimelineRowMetrics.fileNameHeight)
        #expect(heights[0] == heights[1])
    }

    /// A failed upload, a message without files and a cancelled upload's notice carry no caption.
    @Test func failedOrTextlessSendsCarryNone() throws {
        let failed = try Self.echo(.file, phase: .failed(.noAnswer))
        var text = OutgoingEchoItem(transaction: try TransactionId("text"), kind: .message, body: UserText("hello"), phase: .sending, queue: .waiting)
        text.stamp = EchoStamp(instant: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM")

        let captions = [failed.content, .outgoing(text)].map { content -> String? in
            guard case .outgoing(let echo) = content else { return nil }
            return SendingState.filesCaption(of: echo)
        }

        #expect(captions == [nil, nil])
        #expect(!Self.drawing(of: failed).lines.contains { $0.text == L10n.timelineSending() })
    }

    /// The row's drawing at 900 pt.
    static func drawing(of row: TimelineItem) -> RowDrawing {
        let height = TimelineRowMetrics.height(of: row, textHeight: 18, textWidth: TimelineRowMetrics.textWidth(inTableOf: 900))
        return TimelineRowLines.drawing(for: row, width: 900, height: height, context: TranscriptSendingTests.context(), reveal: .resting)
    }

    /// An own echo of `media` in `phase`, a run's first row.
    static func echo(_ media: EchoMedia, phase: OutgoingPhase) throws -> TimelineItem {
        var echo = OutgoingEchoItem(transaction: try TransactionId("files"), kind: .media, body: UserText("report.pdf"), phase: phase, queue: .waiting)
        echo.media = media
        echo.stamp = EchoStamp(instant: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM")
        var row = TimelineItem(id: .item(.outgoing(echo.transaction)), content: .outgoing(echo))
        row.placement = RowPlacement(run: .first, ownSender: OwnSender(user: TranscriptSendingTests.me, label: .named(UserText("Noor"))))
        return row
    }
}
