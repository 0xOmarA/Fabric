import AppKit
import FabricCore
import FabricRichText
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTextLayout
import FabricUI
import Foundation
import Testing

@testable import FabricPresentation

/// A link to a message in a transcript row (DESIGN.md 3.8, Pills; owner's decision 2026-11-18), rendered in light and
/// dark: with the sender's words, the words as link text and then the message's pill, "Message in Big Room"; as a bare
/// address, the pill alone. The row's label reads what is drawn. IDs are made up on example.org.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MessageLinkRenders {
    /// The link's address.
    static let address = "https://matrix.to/#/!big:example.org/$first:example.org"

    /// Each message renders in light and dark, drawing and reading the words and the pill, or the pill alone.
    @Test func aMessageLinkWithWordsAndABareOneRenderInLightAndDark() throws {
        // Arrange
        let folder = try DesignRenders.folder(named: "message-links")
        let rows: [(state: String, html: String, drawn: String, label: String)] = [
            (
                "message-link-with-the-senders-words", "see <a href='\(Self.address)'>the first message of the big room</a> for the plan",
                "see the first message of the big room Message in Big Room for the plan", "the first message of the big room, Message in Big Room"
            ),
            ("message-link-as-a-bare-address", "see <a href='\(Self.address)'>\(Self.address)</a> for the plan", "see Message in Big Room for the plan", "Message in Big Room"),
        ]
        let names = TimelineMentionNames()
        names.learn(rooms: [(id: try RoomId("!big:example.org"), alias: nil, name: UserText("Big Room"))])

        // Act
        var outputs: [RenderOutput] = []
        var seen: [(drawn: String, label: String, pills: Int)] = []
        for row in rows {
            for appearance in RenderSet.a.appearances {
                let item = try Self.message(html: row.html)
                let (window, view, prepared) = try Self.window(showing: item, dark: appearance == .dark, names: names)
                let key = try RenderKey(surface: "s8", state: row.state, appearance: appearance)
                outputs.append(try WindowRenderer.render(window, RenderRequest(key: key), into: folder))
                let pills = prepared.decorations.count { if case .pill = $0.kind { true } else { false } }
                seen.append((Self.withoutIsolates(prepared.text(in: prepared.fullRange)), Self.withoutIsolates(view.accessibilityLabel() ?? ""), pills))
                window.close()
            }
        }

        // Assert
        #expect(outputs.count == rows.count * RenderSet.a.appearances.count)
        #expect(outputs.allSatisfy { FileManager.default.fileExists(atPath: $0.png.path(percentEncoded: false)) })
        for (index, row) in rows.enumerated() {
            for appearance in RenderSet.a.appearances.indices {
                let drawn = seen[index * RenderSet.a.appearances.count + appearance]
                #expect(drawn.drawn == row.drawn)
                #expect(drawn.label.contains(row.label), "\(drawn.label)")
                #expect(drawn.pills == 1)
            }
        }
    }

    /// `text` without the isolation marks around a name the localised words carry (U+2068, U+2069).
    static func withoutIsolates(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{2068}", with: "").replacingOccurrences(of: "\u{2069}", with: "")
    }

    /// Ava's message holding `html`.
    static func message(html: String) throws -> TimelineItem {
        let header = EventHeader(
            event: try EventId("$link-render:example.org"), sender: try UserId("@ava:example.org"), senderLabel: .named(UserText("Ava")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "9:00 AM", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted)
        let message = MessageItem(
            header: header, style: .text, document: RichContent.document(html: html), mentions: DocumentMentions(users: [], room: .absent), reply: .none,
            mentionsOfYou: MentionsOfYou(pills: .none, highlight: .notHighlighted))
        var row = TimelineItem(id: .item(.event(header.event)), content: .message(message))
        row.placement = RowPlacement(run: .first)
        return row
    }

    /// An offscreen window of the standard width holding one timeline row showing `item`, its text laid out for the dark
    /// appearance when `dark`, else the light one, with the window's `names`.
    static func window(showing item: TimelineItem, dark: Bool, names: TimelineMentionNames) throws -> (NSWindow, TimelineRowView, PreparedText) {
        guard case .message(let message) = item.content else {
            throw RenderSetupError.notAMessage
        }
        let window = FixtureWindows.make(size: DesignSize(width: 900, height: 200))
        let textWidth = TimelineRowMetrics.textWidth(inTableOf: 900)
        let prepared = TextLayoutEngine.preparedText(
            for: LayoutRequest(
                document: message.document, width: try LayoutWidth(points: Double(textWidth)),
                style: StyleSheet.transcript(textSize: .standard, appearance: dark ? .dark : .light), names: names, details: .allCollapsed))
        let context = TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: names, locale: Locale(identifier: "en_US"))
        let textHeight = CGFloat(prepared.size.height)
        let height = TimelineRowMetrics.height(of: item, textHeight: textHeight, textWidth: textWidth)
        let view = TimelineRowView(frame: NSRect(x: 0, y: 200 - height - 40, width: 900, height: height))
        view.configure(TimelineRowConfiguration(item: item, prepared: prepared, textHeight: textHeight, image: nil, context: context, handler: QuietLinkRowHandler()))
        window.contentView?.addSubview(view)
        view.layoutSubtreeIfNeeded()
        view.layout()
        return (window, view, prepared)
    }
}

/// A row handler that does nothing: the render only draws.
private final class QuietLinkRowHandler: TimelineRowHandling {
    /// Nothing.
    func perform(_ action: TimelineRowAction, on item: TimelineItem) {}
    /// Nothing.
    func open(_ target: RegionTarget) {}
    /// Nothing.
    func accessibilityFocusChanged(_ row: TimelineRowID, focus: RowFocus) {}
}

/// A render whose item is not what the suite draws.
enum RenderSetupError: Error {
    /// The item is not a message.
    case notAMessage
}
