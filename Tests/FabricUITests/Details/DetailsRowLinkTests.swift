import AppKit
import FabricComponents
import FabricUI
import Testing

/// The Topic row's links (DESIGN.md 3.13.2, "links active"): only the topic draws its web addresses as links, and a
/// click on one opens it; every other value (the Address, a Name holding a domain) is plain text.
@MainActor
struct DetailsRowLinkTests {
    /// A row of `label` laid out 512 pt wide in a window, with what its controls sent.
    static func row(_ label: DetailsLabelRow) -> (row: DetailsRowView, window: NSWindow, sent: () -> [DetailsCommand]) {
        var commands: [DetailsCommand] = []
        let row = DetailsRowView(row: .label(label)) { commands.append($0) }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 512, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        row.frame = CGRect(x: 0, y: 0, width: 512, height: row.height(forWidth: 512))
        window.contentView?.addSubview(row)
        row.layoutSubtreeIfNeeded()
        return (row, window, { commands })
    }

    /// A long topic can end in directions or a meeting link. Its last line stays visible and clickable.
    @Test func aLinkBeyondEightLinesReachesItsOwnControl() throws {
        // Arrange
        let address = "https://example.org/map"
        let text = String(repeating: "Directions\n", count: 9) + address
        let shown = Self.row(DetailsLabelRow(label: "Topic", value: text, linksActive: true))

        // Act
        let link = try #require(shown.row.linkRects.last)
        let point = shown.row.convert(CGPoint(x: link.rect.midX, y: link.rect.midY), to: nil)
        let hit = shown.row.hitTest(point)

        // Assert
        #expect(link.rect.minY > 8 * DetailsMetrics.rowLine)
        #expect(shown.row.bounds.contains(link.rect))
        #expect((hit as? DetailsTopicLink)?.address == address)
    }

    /// The colours the row's value draws in, one per run.
    static func colours(of row: DetailsRowView) -> Set<NSColor> {
        guard let value = row.detail?.attributedStringValue, let runs = try? AttributedString(value, including: \.appKit).runs else {
            return []
        }
        return Set(runs.compactMap(\.appKit.foregroundColor))
    }

    /// An Address of `#design-review:example.org` and a Name of "Fabric @ matrix.org" draw in one colour with no link,
    /// though NSDataDetector reads their domains as https links; the Topic's `https://example.org/notes` draws in a
    /// second colour, and a click on it reaches the link's own control and sends the address to open.
    @Test func onlyTheTopicsLinksAreLinksAndAClickOpensThem() throws {
        // Arrange
        let address = Self.row(DetailsLabelRow(label: "Address", value: "#design-review:example.org"))
        let name = Self.row(DetailsLabelRow(label: "Name", value: "Fabric @ matrix.org"))
        let topic = Self.row(DetailsLabelRow(label: "Topic", value: "Notes at https://example.org/notes every Friday", linksActive: true))
        let link = try #require(topic.row.linkRects.first)
        let point = topic.row.convert(CGPoint(x: link.rect.midX, y: link.rect.midY), to: nil)

        // Act
        let hit = topic.row.hitTest(point)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let click = try #require(
                NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: topic.window.windowNumber, context: nil, eventNumber: 0,
                    clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            if type == .leftMouseDown {
                hit?.mouseDown(with: click)
            } else {
                hit?.mouseUp(with: click)
            }
        }

        // Assert
        #expect(address.row.linkRects.isEmpty)
        #expect(name.row.linkRects.isEmpty)
        #expect(Self.colours(of: address.row).count == 1)
        #expect(Self.colours(of: name.row).count == 1)
        #expect(Self.colours(of: topic.row).count == 2)
        #expect(link.address == "https://example.org/notes")
        #expect((hit as? DetailsTopicLink)?.address == "https://example.org/notes")
        #expect(topic.sent() == [.openLink("https://example.org/notes")])
        #expect(address.sent().isEmpty)
    }

    /// A label row's "Edit" sits on a baseline 1 pt under the label's, as Slack's About cards set it (`channel-header/039`),
    /// and a topic's bold run from its HTML rendering draws in the row's bold face, the rest in its regular face.
    @Test func editSitsOnSlacksBaselineAndTheTopicKeepsItsBold() throws {
        // Arrange
        let value = "Launch Oct 14 on track runbook"
        let bold = (value as NSString).range(of: "on track")
        let shown = Self.row(
            DetailsLabelRow(
                label: "Topic", value: value, link: DetailsLink(title: "Edit", command: .editTopic), linksActive: true,
                emphasis: [DetailsEmphasis(location: bold.location, length: bold.length, bold: true, italic: false)]))

        // Act
        let title = shown.row.title
        let link = try #require(shown.row.link)
        let titleBaseline = title.frame.minY + (title.font?.ascender ?? 0)
        let linkFont = try #require(link.attributedTitle.fontAttributes(in: NSRange(location: 0, length: 1))[.font] as? NSFont)
        let linkBaseline = link.frame.minY + linkFont.ascender
        let text = try #require(shown.row.detail?.attributedStringValue)
        let weight = { (offset: Int) in
            (text.fontAttributes(in: NSRange(location: offset, length: 1))[.font] as? NSFont).map { NSFontManager.shared.weight(of: $0) } ?? 0
        }
        withExtendedLifetime(shown.window) {}

        // Assert
        #expect(abs(linkBaseline - titleBaseline - 1) <= 0.5, "\(linkBaseline) against \(titleBaseline)")
        #expect(weight(bold.location) > 6)
        #expect(weight(bold.location + bold.length - 1) > 6)
        #expect(weight(0) <= 6)
        #expect(weight(bold.location + bold.length + 1) <= 6)
    }
}
