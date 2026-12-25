import AppKit
import FabricAPI
import FabricComponents
import FabricCore
import FabricMedia
import FabricRichText
import FabricSync
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestViews
import FabricTextLayout
import Foundation
import Testing

@testable import FabricPresentation
@testable import FabricUI

/// A link to a message in a transcript row (DESIGN.md 3.8, Pills; owner's decision 2026-11-18), rendered in light and
/// dark: with the sender's words, the words as link text and then the message's pill, "Message in Big Room"; as a bare
/// address, the pill alone. The row's label reads what is drawn. IDs are made up on example.org.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MessageLinkRenders {
    /// Exercise both crops in a narrow transcript with Hide Preview showing. The bands expose cropping and distortion.
    @Test(arguments: [120, 600])
    func previewPictureLeavesTheHideControlClear(width: Int) throws {
        let item = try Self.message(html: "See <a href='https://example.org/plan'>the layout</a>.")
        let metadata = #"{"og:title":"Workshop layout","og:site_name":"Studio","og:image":"mxc://example.org/plan","og:image:width":\#(width),"og:image:height":80}"#
        let preview = try #require(LinkPreview(url: try PreviewURL("https://example.org/plan"), body: Data(metadata.utf8)))
        let graphic = try #require(ViewTreeIsland.bitmapContext(width: width, height: 80))
        let bands = [NSColor.systemBlue, .systemYellow, .systemTeal, .systemIndigo, .systemOrange, .systemMint]
        for (index, colour) in bands.enumerated() {
            graphic.setFillColor(colour.cgColor)
            graphic.fill(CGRect(x: index * width / bands.count, y: 0, width: width / bands.count, height: 80))
        }
        let card = LinkPreviewCard(preview, image: graphic.makeImage())
        let state = width == 120 ? "link-preview-thumbnail" : "link-preview-wide-crop"
        for appearance in SnapshotAppearance.allCases {
            let (window, row, _) = try Self.window(
                showing: item, dark: appearance == .dark, names: TimelineMentionNames(), previews: [card], width: 320)
            defer { window.close() }
            let view = try #require(row.previewCards.first)
            view.setHovering(true)
            let size = DesignSize(width: 320, height: Int(window.frame.height))
            let key = try RenderKey(surface: "s8", state: state, appearance: appearance, size: size)
            _ = try WindowRenderer.render(window, RenderRequest(key: key))
            #expect(!view.picture.isHidden && view.hideButton.image != nil)
            #expect(width == 120 ? view.picture.frame.size == CGSize(width: 80, height: 80) : view.picture.frame.width > 160)
            #expect(view.bounds.contains(view.picture.frame) && !view.picture.frame.intersects(view.hideButton.frame))
        }
    }

    /// A message with two previewable links shows the first card while the second request is still pending.
    @Test func aPartlyLoadedPreviewRowKeepsTheResolvedCard() throws {
        let url = try PreviewURL("https://example.org/first")
        let preview = try #require(LinkPreview(
            url: url, body: Data(#"{"og:title":"The final plan","og:site_name":"Example","og:description":"Review the schedule before the meeting."}"#.utf8)))
        let item = try Self.message(html: "See <a href='https://example.org/first'>the plan</a> and <a href='https://example.org/second'>the notes</a>.")
        let cards = [LinkPreviewCard(preview, image: nil)]
        let names = TimelineMentionNames()
        var outputs: [RenderOutput] = []

        for appearance in SnapshotAppearance.allCases {
            let (window, view, _) = try Self.window(showing: item, dark: appearance == .dark, names: names, previews: cards)
            defer { window.close() }
            let size = DesignSize(width: Int(window.frame.width), height: Int(window.frame.height))
            let key = try RenderKey(surface: "s8", state: "link-preview-partial", appearance: appearance, size: size)
            outputs.append(try WindowRenderer.render(window, RenderRequest(key: key)))
            #expect(view.previewCards.filter { !$0.isHidden }.count == 1)
        }

        #expect(outputs.count == 2)
        for output in outputs {
            let words = RenderedText.texts(in: output.sidecar)
            #expect(RenderedText.contains("The final plan", in: words))
            #expect(RenderedText.contains("Example", in: words))
        }
    }

    static let address = "https://matrix.to/#/!big:example.org/$first:example.org"

    /// Each message renders in light and dark, drawing and reading the words and the pill, or the pill alone.
    @Test func aMessageLinkWithWordsAndABareOneRenderInLightAndDark() throws {
        let rows: [(state: String, html: String, drawn: String, label: String)] = [
            (
                "message-link-with-the-senders-words", "see <a href='\(Self.address)'>the first message of the big room</a> for the plan",
                "see the first message of the big room Message in Big Room for the plan", "the first message of the big room, Message in Big Room"
            ),
            ("message-link-as-a-bare-address", "see <a href='\(Self.address)'>\(Self.address)</a> for the plan", "see Message in Big Room for the plan", "Message in Big Room"),
        ]
        let names = TimelineMentionNames()
        names.learn(rooms: [(id: try RoomId("!big:example.org"), alias: nil, name: UserText("Big Room"))])

        var outputs: [RenderOutput] = []
        var seen: [(drawn: String, label: String, pills: Int)] = []
        for row in rows {
            for appearance in SnapshotAppearance.allCases {
                let item = try Self.message(html: row.html)
                let (window, view, prepared) = try Self.window(showing: item, dark: appearance == .dark, names: names)
                let key = try RenderKey(surface: "s8", state: row.state, appearance: appearance)
                outputs.append(try WindowRenderer.render(window, RenderRequest(key: key)))
                let pills = prepared.decorations.count { if case .pill = $0.kind { true } else { false } }
                seen.append((Self.withoutIsolates(prepared.text(in: prepared.fullRange)), Self.withoutIsolates(view.accessibilityLabel() ?? ""), pills))
                window.close()
            }
        }

        #expect(outputs.count == rows.count * SnapshotAppearance.allCases.count)
        for (index, row) in rows.enumerated() {
            for appearance in SnapshotAppearance.allCases.indices {
                let drawn = seen[index * SnapshotAppearance.allCases.count + appearance]
                #expect(drawn.drawn == row.drawn)
                #expect(drawn.label.contains(row.label), "\(drawn.label)")
                #expect(drawn.pills == 1)
            }
        }
    }

    /// A list row with a chip still draws the following word's glyphs in the body colour.
    @Test(arguments: [SnapshotAppearance.light, .dark])
    func aWordAfterInlineCodeRendersInTheBodyColour(_ appearance: SnapshotAppearance) throws {
        let item = try Self.message(html: "<ul><li>before <code>code</code> after</li></ul>")
        let (window, row, text) = try Self.window(showing: item, dark: appearance == .dark, names: TimelineMentionNames())
        defer { window.close() }
        let key = try RenderKey(surface: "s8", state: "inline-code-in-list", appearance: appearance)
        let after = (text.attributedString.string as NSString).range(of: "after")
        let rect = try #require(text.selectionRects(for: text.snapped(after.location..<NSMaxRange(after))).first)
        let body = FabricColor.resolved(.bodyText, in: appearance == .dark ? .dark : .light)
        let expected = SRGBColour(red: Double(body.red), green: Double(body.green), blue: Double(body.blue))

        let output = try WindowRenderer.render(window, RenderRequest(key: key))
        let inWindow = row.textView.convert(rect.cgRect, to: nil)
        let frame = DesignRect(
            x: Double(inWindow.minX), y: Double(window.frame.height - inWindow.maxY), width: Double(inWindow.width), height: Double(inWindow.height))
        let background = try #require(ContrastSampler.background(around: frame, in: output.pixels))
        let ink = try #require(ContrastSampler.ink(in: frame, against: background, in: output.pixels))

        print("Inline code suffix \(appearance.rawValue): expected \(expected.hex), sampled \(ink.hex)")
        #expect(ink.deltaE(to: expected) < 1, "After inline code, body ink was \(ink.hex), expected \(expected.hex)")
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
    static func window(
        showing item: TimelineItem, dark: Bool, names: TimelineMentionNames, previews: [LinkPreviewCard] = [], width: Int = 900
    ) throws -> (NSWindow, TimelineRowView, PreparedText) {
        guard case .message(let message) = item.content else {
            throw RenderSetupError.notAMessage
        }
        let windowHeight = previews.isEmpty ? 200 : 300
        let window = FixtureWindows.make(size: DesignSize(width: width, height: windowHeight))
        let textWidth = TimelineRowMetrics.textWidth(inTableOf: CGFloat(width))
        let prepared = TextLayoutEngine.preparedText(
            for: LayoutRequest(
                document: message.document, width: try LayoutWidth(points: Double(textWidth)),
                style: StyleSheet.transcript(textSize: .standard, appearance: dark ? .dark : .light), names: names, details: .allCollapsed))
        let context = TimelineRowContext(backward: .idle, freshness: .neverLoaded, names: names, locale: Locale(identifier: "en_US"))
        let textHeight = CGFloat(prepared.size.height)
        let previewHeight = LinkPreviewCardLayout.height(of: previews, column: textWidth, scale: .standard)
        let measurement = TimelineRowMetrics.measure(of: item, textHeight: textHeight, textWidth: textWidth, previews: previewHeight)
        let height = measurement.height
        let view = TimelineRowView(frame: NSRect(x: 0, y: CGFloat(windowHeight) - height - 40, width: CGFloat(width), height: height))
        view.configure(TimelineRowConfiguration(
            item: item, prepared: prepared, textHeight: textHeight, image: nil, context: context, handler: QuietLinkRowHandler(),
            previews: previews, measurement: measurement))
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
