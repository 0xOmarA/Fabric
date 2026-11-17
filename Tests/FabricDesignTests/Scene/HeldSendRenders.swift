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

/// The held rows of DESIGN.md 3.12.2 in set A, rendered in light and in dark: an own message held because it waited an
/// hour without a connection ("Not sent. There was no connection for over an hour." with Send Now and Delete) and, as a
/// variant, a message whose reaction is held; a message waiting behind a held one; and a held room act ("Not done. …"
/// with Try Again and Delete).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HeldSendRenders {
    /// The set A state of the row.
    static let state = "held-it-waited-for-a-connection-for-an-hour-of"
    /// The account.
    static let me = try! UserId("@noor:example.org")

    /// The held message, the message with a held reaction, a message waiting behind a held one and a held room act render
    /// in light and dark: a held row draws its line with its two controls in the row (Send Now or Try Again, and Delete);
    /// the waiting row draws no line and no control and says its wait to VoiceOver.
    @Test func theHeldRowsRenderInLightAndDark() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "sending-states")
        let rows: [HeldRender] = [
            HeldRender(state: Self.state, variant: nil, item: try Self.heldMessage(), line: "Not sent. There was no connection for over an hour.", fix: "Send Now"),
            HeldRender(
                state: Self.state, variant: "reaction", item: try Self.messageWithHeldReaction(),
                line: "Reaction not sent. There was no connection for over an hour.", fix: "Send Now"),
            HeldRender(state: "waiting-behind-a-held-one-a-message-reaction", variant: nil, item: try Self.behindHeld(), line: nil, fix: nil),
            HeldRender(
                state: "a-held-room-act-an-invitation-a-removal-a-ban-a", variant: nil, item: try Self.heldAct(),
                line: "Not done. There was no connection for over an hour.", fix: "Try Again"),
        ]

        // Act
        var outputs: [RenderOutput] = []
        var drawn: [(lines: [String], fix: String?, delete: String?, label: String)] = []
        for row in rows {
            for appearance in RenderSet.a.appearances {
                let (window, view) = Self.window(showing: row.item)
                let key = try RenderKey(surface: "s12", state: row.state, appearance: appearance, variant: row.variant)
                outputs.append(try WindowRenderer.render(window, RenderRequest(key: key), into: folder))
                drawn.append(
                    (
                        view.drawnLines.map(\.text), view.inlineFixButton.flatMap { $0.isHidden ? nil : $0.title },
                        view.inlineDeleteButton.flatMap { $0.isHidden ? nil : $0.title }, view.accessibilityLabel() ?? ""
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
                if let line = row.line {
                    #expect(seen.lines.contains(line), "\(seen.lines)")
                    #expect(seen.fix == row.fix)
                    #expect(seen.delete == "Delete")
                } else {
                    #expect(seen.fix == nil && seen.delete == nil)
                    #expect(seen.label.hasSuffix("Waiting for the message before it"), "\(seen.label)")
                }
            }
        }
    }

    /// Noor's message waiting behind a held one, past its first 2 s.
    static func behindHeld() throws -> TimelineItem {
        var echo = OutgoingEchoItem(
            transaction: try TransactionId("behind-render"), kind: .message, body: UserText("And the slides."), phase: .queued, queue: .behindHeld(.message))
        echo.pendingLook = .shown
        echo.stamp = EchoStamp(instant: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM")
        var row = TimelineItem(id: .item(.outgoing(echo.transaction)), content: .outgoing(echo))
        row.placement = RowPlacement(run: .first, ownSender: OwnSender(user: me, label: .named(UserText("Noor"))))
        return row
    }

    /// Noor's invitation of Ava held after an hour without a connection.
    static func heldAct() throws -> TimelineItem {
        let act = HeldAct(intent: IntentID.random(), act: .invite(try UserId("@ava:example.org")), standing: .stillPossible, reach: .nothingLeft)
        var echo = OutgoingEchoItem(transaction: act.rowTransaction, kind: .stateChange, body: nil, phase: .queued, queue: .parked(.noConnection))
        echo.heldAct = act
        echo.stamp = EchoStamp(instant: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM")
        var row = TimelineItem(id: .item(.outgoing(echo.transaction)), content: .outgoing(echo))
        row.placement = RowPlacement(run: .first, ownSender: OwnSender(user: me, label: .named(UserText("Noor"))))
        return row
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

/// One held state's render: its set A state and variant, the row, its line's words (none for a waiting row) and its
/// inline fix.
private struct HeldRender {
    /// The set A state.
    let state: String
    /// The variant, if any.
    let variant: String?
    /// The row.
    let item: TimelineItem
    /// The failure line's words, nil for a row that draws none.
    let line: String?
    /// The inline fix's title.
    let fix: String?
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
