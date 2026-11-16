import AppKit
import FabricCore
import FabricRichText
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTextLayout
import FabricUI
import FabricWork
import Foundation
import Testing

@testable import FabricPresentation

/// The held row of DESIGN.md 3.12.2, set A's state `s12/held-it-waited-for-a-connection-for-an-hour-of`: an own message
/// held because it waited an hour without a connection, its failure line "Not sent. There was no connection for over an
/// hour." with Send Now and Delete, rendered in light and in dark; and, as a variant of the same row, a message whose
/// reaction is held, which carries the same line naming the reaction.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HeldSendRenders {
    /// The set A state of the row.
    static let state = "held-it-waited-for-a-connection-for-an-hour-of"
    /// The account.
    static let me = try! UserId("@noor:example.org")

    /// The held message and the message with a held reaction render in light and dark, each drawing its line, Send Now
    /// and Delete in the row: the words among the row's drawn lines, the two controls shown inside it.
    @Test func theHeldRowRendersInLightAndDark() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "sending-states")
        let rows: [(variant: String?, item: TimelineItem, words: String)] = [
            (nil, try Self.heldMessage(), "Not sent. There was no connection for over an hour."),
            ("reaction", try Self.messageWithHeldReaction(), "Reaction not sent. There was no connection for over an hour."),
        ]

        // Act
        var outputs: [RenderOutput] = []
        var drawn: [(lines: [String], send: String?, delete: String?)] = []
        for row in rows {
            for appearance in RenderSet.a.appearances {
                let (window, view) = Self.window(showing: row.item)
                let key = try RenderKey(surface: "s12", state: Self.state, appearance: appearance, variant: row.variant)
                outputs.append(try WindowRenderer.render(window, RenderRequest(key: key), into: folder))
                drawn.append(
                    (
                        view.drawnLines.map(\.text), view.inlineFixButton.flatMap { $0.isHidden ? nil : $0.title },
                        view.inlineDeleteButton.flatMap { $0.isHidden ? nil : $0.title }
                    ))
                window.close()
            }
        }

        // Assert
        #expect(outputs.count == rows.count * RenderSet.a.appearances.count)
        #expect(outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.png.path(percentEncoded: false)) })
        for (index, row) in rows.enumerated() {
            for appearance in RenderSet.a.appearances.indices {
                let seen = drawn[index * RenderSet.a.appearances.count + appearance]
                #expect(seen.lines.contains(row.words), "\(seen.lines)")
                #expect(seen.send == "Send Now")
                #expect(seen.delete == "Delete")
            }
        }
    }

    /// An offscreen window of the standard width holding one timeline row showing `item`, laid out.
    static func window(showing item: TimelineItem) -> (NSWindow, TimelineRowView) {
        let window = FixtureWindows.make(size: DesignSize(width: 900, height: 200))
        let context = TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: NoMentionNames(), locale: Locale(identifier: "en_US"))
        let height = TimelineRowMetrics.height(of: item, textHeight: 18, textWidth: TimelineRowMetrics.textWidth(inTableOf: 900))
        let view = TimelineRowView(frame: NSRect(x: 0, y: 200 - height - 40, width: 900, height: height))
        view.configure(TimelineRowConfiguration(item: item, prepared: nil, textHeight: 18, image: nil, context: context, handler: InertRowHandler()))
        window.contentView?.addSubview(view)
        view.layoutSubtreeIfNeeded()
        view.layout()
        return (window, view)
    }

    /// Noor's message held after an hour without a connection.
    static func heldMessage() throws -> TimelineItem {
        var echo = OutgoingEchoItem(
            transaction: try TransactionId("held-render"), kind: .message, body: UserText("See you at the launch review."), phase: .queued,
            queue: .parked(.noConnection))
        echo.stamp = EchoStamp(instant: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM")
        var row = TimelineItem(id: .item(.outgoing(echo.transaction)), content: .outgoing(echo))
        row.placement = RowPlacement(run: .first, ownSender: OwnSender(user: me, label: .named(UserText("Noor"))))
        return row
    }

    /// Noor's sent message whose reaction is held.
    static func messageWithHeldReaction() throws -> TimelineItem {
        var header = EventHeader(
            event: try EventId("$reacted"), sender: me, senderLabel: .named(UserText("Noor")), authorship: .own,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted)
        header.heldRelation = .held(HeldRelation(transaction: try TransactionId("held-reaction"), kind: .reaction, withdrawal: .possible))
        let message = MessageItem(
            header: header, style: .text, document: RichContent.document(plainBody: "Launch notes are up."),
            mentions: DocumentMentions(users: [], room: .absent), reply: .none, mentionsOfYou: MentionsOfYou(pills: .none, highlight: .notHighlighted))
        var row = TimelineItem(id: .item(.event(header.event)), content: .message(message))
        row.placement = RowPlacement(run: .first)
        return row
    }
}

/// A row handler that does nothing: the render only draws.
private final class InertRowHandler: TimelineRowHandling {
    /// Nothing.
    func perform(_ action: TimelineRowAction, on item: TimelineItem) {}
    /// Nothing.
    func open(_ target: RegionTarget) {}
    /// Nothing.
    func accessibilityFocusChanged(_ row: TimelineRowID, focus: RowFocus) {}
}
