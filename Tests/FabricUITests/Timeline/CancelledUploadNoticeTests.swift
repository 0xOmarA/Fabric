import AppKit
import FabricComponents
import FabricCore
import FabricStore
import FabricStrings
import FabricSync
import FabricUI
import Foundation
import Testing

@testable import FabricPresentation

/// The notice where an own message was whose upload the user cancelled after its file reached the server (DESIGN 3.11.8,
/// owner's words of 2026-11-13), and the composer pill's last stretch: a quiet notice, never red, with the owner's title
/// and explanation for what the server kept, Dismiss as its one control, the same words for VoiceOver, read out when the
/// notice takes the place of the uploading message; and "Finishing…" in place of 100% while every byte has gone and the
/// server has not answered.
@MainActor
struct CancelledUploadNoticeTests {
    /// A file the server answered, in a room that is not encrypted: the title says it was already uploaded and the
    /// explanation says who can delete it; nothing is drawn in the failure style, the glyph is the grey information mark,
    /// and the one control is Dismiss.
    @Test func uploadedFileNoticeSaysWhoCanDeleteIt() throws {
        // Arrange
        let row = try Self.notice(LeftUpload(reach: .file, protection: .readable))
        let height = TimelineRowMetrics.height(of: row, textHeight: 18, textWidth: 600)

        // Act
        let drawing = TimelineRowLines.drawing(for: row, width: 900, height: height, context: TranscriptSendingTests.context(), reveal: .resting)
        let title = drawing.lines.first { $0.style == .notice }.map { TranscriptSendingTests.withoutIsolates($0.text) }
        let text = drawing.lines.filter { $0.style == .summary }.map(\.text).joined(separator: " ")

        // Assert
        #expect(title == "“report.pdf” was already uploaded when you cancelled.")
        #expect(
            text == "It wasn't sent to anyone, and nobody has a link to it. Your server keeps uploaded files and doesn't let Fabric delete them. "
                + "Its administrator can.")
        #expect(!drawing.lines.contains { $0.style == .failure })
        #expect(drawing.marks.contains { if case .symbol(.infoCircle, _, _, .metaText) = $0.shape { true } else { false } })
        #expect(drawing.failure?.fix?.action == .dismissNotice && drawing.failure?.fix?.title == "Dismiss")
        #expect(drawing.failure?.delete == nil)
    }

    /// A body handed over whole before the answer: the title says it may already have been uploaded; in an encrypted room
    /// the explanation says nobody can open what reached the server.
    @Test func noticeWordsFollowWhatTheServerKept() throws {
        // Arrange
        let rows = [
            try Self.notice(LeftUpload(reach: .possiblyFile, protection: .readable)), try Self.notice(LeftUpload(reach: .file, protection: .encrypted)),
        ]

        // Act
        let states = rows.map { row -> SendingState? in
            guard case .outgoing(let echo) = row.content else {
                return nil
            }
            guard case .notice(let title, let text) = SendingState(echo) else {
                return SendingState(echo)
            }
            return .notice(title: TranscriptSendingTests.withoutIsolates(title), text: text)
        }

        // Assert
        #expect(
            states[0]
                == .notice(
                    title: "“report.pdf” may already have been uploaded when you cancelled.",
                    text: "It wasn't sent to anyone, and nobody has a link to it. Your server keeps uploaded files and doesn't let Fabric delete them. "
                        + "Its administrator can."))
        #expect(
            states[1]
                == .notice(
                    title: "“report.pdf” was already uploaded when you cancelled.",
                    text: "It wasn't sent to anyone. What reached your server is encrypted and its key was never sent, so nobody can open it."))
    }

    /// The explanation wraps at its spaces in a narrow column, each line inside it, and the row grows by a line for each
    /// line more, so none of it is cut off.
    @Test func explanationWrapsInANarrowColumn() throws {
        // Arrange
        let row = try Self.notice(LeftUpload(reach: .file, protection: .readable))

        // Act
        let wide = TimelineRowMetrics.height(of: row, textHeight: 18, textWidth: 900)
        let narrow = TimelineRowMetrics.height(of: row, textHeight: 18, textWidth: 240)
        let drawing = TimelineRowLines.drawing(for: row, width: 340, height: narrow, context: TranscriptSendingTests.context(), reveal: .resting)
        let lines = drawing.lines.filter { $0.style == .summary }
        let measured = lines.map { ($0.text as NSString).size(withAttributes: [.font: RowLineStyle.summary.font]).width }

        // Assert
        #expect(lines.count >= 3)
        #expect(narrow - wide >= CGFloat(lines.count - 2) * 18)
        #expect(measured.allSatisfy { $0 <= TimelineRowMetrics.textWidth(inTableOf: 340) })
    }

    /// Dismiss reaches the timeline with the row as the notice's action; its fix menu holds Dismiss and its words, and
    /// VoiceOver hears the line as the title then the explanation.
    @Test func dismissIsTheNoticesActionAndVoiceOverHearsTheWords() throws {
        // Arrange
        let row = try Self.notice(LeftUpload(reach: .file, protection: .encrypted))
        let handler = SendingRowHandler()
        let view = TranscriptSendingTests.rowView(showing: row, handler: handler)

        // Act
        view.inlineFixButton?.performClick(nil)
        let menu = try #require(view.fixMenu)
        let line = try #require(view.failureLineElement)

        // Assert
        #expect(handler.performed == [.dismissNotice])
        #expect(menu.items.first?.title == "Dismiss")
        #expect(
            TranscriptSendingTests.withoutIsolates(line.accessibilityLabel() ?? "")
                == "“report.pdf” was already uploaded when you cancelled. It wasn't sent to anyone. What reached your server is encrypted and its key "
                + "was never sent, so nobody can open it.")
    }

    /// VoiceOver reads a notice once, when it takes the place of the message that was uploading; a notice already shown,
    /// or one the room opens with, is not read.
    @Test func aNoticeIsReadWhenItReplacesTheUploadingMessage() throws {
        // Arrange
        let uploading = try TranscriptSendingTests.echo("report", phase: .uploading(done: 10, total: 100))
        let notice = try Self.notice(LeftUpload(reach: .file, protection: .readable), id: "report")

        // Act
        let atTheCancel = TimelineViewController.newNotices(from: [uploading], to: [notice]).map(TranscriptSendingTests.withoutIsolates)
        let afterIt = TimelineViewController.newNotices(from: [notice], to: [notice])
        let atOpening = TimelineViewController.newNotices(from: [], to: [notice])

        // Assert
        #expect(atTheCancel.count == 1 && atTheCancel.first?.hasPrefix("“report.pdf” was already uploaded") == true)
        #expect(afterIt.isEmpty)
        #expect(atOpening.isEmpty)
    }

    /// The pill reads the share while bytes go and "Finishing…" once all went, for the eye and for VoiceOver alike.
    @Test func pillSaysFinishingOnceEveryByteWent() {
        // Arrange
        let pill = ComposerUploadPill()
        let label = L10n.composerUploadingOne(name: "report.pdf")

        // Act
        pill.show(ComposerUploads(label: label, fraction: 0.4))
        let going = (pill.percentage.stringValue, pill.accessibilityValue() as? String)
        pill.show(ComposerUploads(label: label, fraction: 1))
        let finishing = (pill.percentage.stringValue, pill.accessibilityValue() as? String)

        // Assert
        #expect(going.0 == "40%" && going.1 == "40%")
        #expect(finishing.0 == "Finishing…" && finishing.1 == "Finishing…")
        #expect(pill.accessibilityLabel() == label)
    }

    /// The notice of `left` for a file named report.pdf, in transaction `id`, starting a run of the account named Noor.
    static func notice(_ left: LeftUpload, id: String = "cancelled") throws -> TimelineItem {
        var echo = OutgoingEchoItem(transaction: try TransactionId(id), kind: .media, body: UserText("report.pdf"), phase: .withdrawn(left), queue: .waiting)
        echo.media = EchoMedia.file
        echo.stamp = EchoStamp(instant: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM")
        var row = TimelineItem(id: .item(.outgoing(echo.transaction)), content: .outgoing(echo))
        row.placement = RowPlacement(run: .first, ownSender: OwnSender(user: TranscriptSendingTests.me, label: .named(UserText("Noor"))))
        return row
    }
}
