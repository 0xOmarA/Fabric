import AppKit
import FabricComponents
import FabricCore
import FabricProtocol
import FabricStore
import FabricStrings
import FabricSync
import FabricUI
import Foundation
import Testing

@testable import FabricPresentation

/// "Sending…" over a message's files while they are on their way, as Slack writes "Sending..." over its attachments: in
/// the file name's quiet style, at the text column, in the slot a stored picture's name takes; never once the send
/// failed, nor over a message without files.
@MainActor
struct FilesCaptionTests {
    /// A file and a picture on their way, queued, uploading, sending or sent and not yet placed, carry the caption at the
    /// top of their content, and the row grows by its line; a picture's row leaves out its name, whatever its text.
    @Test func filesOnTheirWayCarryTheCaption() throws {
        // Arrange
        let phases: [OutgoingPhase] = [.queued, .uploading(done: 10, total: 100), .sending, .sent(try EventId("$sent:example.org"))]
        let files = try phases.map { try Self.echo(.file, phase: $0) }
        let picture = try Self.echo(.visual(DeclaredSize.valid(try PixelSize(width: 1600, height: 1200))), phase: .sending)

        // Act
        let captions = files.map { row in
            Self.drawing(of: row).lines.filter { $0.style == .fileName && $0.text == L10n.timelineSending() }.map(\.frame)
        }
        let fileHeight = TimelineRowMetrics.height(of: files[0], textHeight: 18, textWidth: 600)
        let pictureHeights = [18.0, 44.0].map { TimelineRowMetrics.height(of: picture, textHeight: $0, textWidth: 600) }
        let top = TimelineRowMetrics.contentTop(of: files[0])

        if let folder = ProcessInfo.processInfo.environment["FABRIC_COMPONENT_GALLERY_DIR"] {
            for (name, row) in [("file", files[1]), ("picture", picture)] {
                let view = TranscriptSendingTests.rowView(showing: row)
                view.appearance = NSAppearance(named: .darkAqua)
                let render = try GalleryRenderer.bitmap(of: view)
                try #require(render.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appendingPathComponent("files-caption-\(name).png"))
            }
        }

        // Assert
        #expect(captions.allSatisfy { $0.count == 1 && $0[0].minX == TimelineRowMetrics.textLeading && $0[0].minY == top }, "\(captions)")
        #expect(captions[0].first?.height == TimelineRowMetrics.fileNameHeight)
        let slots = TimelineRowMetrics.fileNameAbove + TimelineRowMetrics.fileNameHeight + TimelineRowMetrics.mediaAbove + TimelineRowMetrics.fileCardHeight
        #expect(fileHeight == max(top + slots + TimelineRowMetrics.runBottom, 48), "\(fileHeight)")
        #expect(pictureHeights[0] == pictureHeights[1], "a picture on its way draws no text: \(pictureHeights)")
    }

    /// A failed upload, a message without files and a cancelled upload's notice carry no caption.
    @Test func failedOrTextlessSendsCarryNone() throws {
        // Arrange
        let failed = try Self.echo(.file, phase: .failed(.noAnswer))
        var text = OutgoingEchoItem(transaction: try TransactionId("text"), kind: .message, body: UserText("hello"), phase: .sending, queue: .waiting)
        text.stamp = EchoStamp(instant: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM")

        // Act
        let captions = [failed.content, .outgoing(text)].map { content -> String? in
            guard case .outgoing(let echo) = content else { return nil }
            return SendingState.filesCaption(of: echo)
        }

        // Assert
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
