import AppKit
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

    /// The colours the row's value draws in, one per run.
    static func colours(of row: DetailsRowView) -> Set<NSColor> {
        guard let value = row.detail?.attributedStringValue else {
            return []
        }
        var colours: Set<NSColor> = []
        value.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: value.length)) { colour, _, _ in
            if let colour = colour as? NSColor {
                colours.insert(colour)
            }
        }
        return colours
    }

    /// An Address of `#design-review:example.org` and a Name of "Fabric @ matrix.org" draw in one colour with no link,
    /// though NSDataDetector reads their domains as https links; the Topic's `https://example.org/notes` draws in a
    /// second colour, and a click on it sends the address to open.
    @Test func onlyTheTopicsLinksAreLinksAndAClickOpensThem() throws {
        // Arrange
        let address = Self.row(DetailsLabelRow(label: "Address", value: "#design-review:example.org"))
        let name = Self.row(DetailsLabelRow(label: "Name", value: "Fabric @ matrix.org"))
        let topic = Self.row(DetailsLabelRow(label: "Topic", value: "Notes at https://example.org/notes every Friday", linksActive: true))
        let link = try #require(topic.row.linkRects.first)
        let point = topic.row.convert(CGPoint(x: link.rect.midX, y: link.rect.midY), to: nil)

        // Act
        let click = try #require(
            NSEvent.mouseEvent(
                with: .leftMouseUp, location: point, modifierFlags: [], timestamp: 0, windowNumber: topic.window.windowNumber, context: nil, eventNumber: 0,
                clickCount: 1, pressure: 0))
        topic.row.mouseUp(with: click)

        // Assert
        #expect(address.row.linkRects.isEmpty)
        #expect(name.row.linkRects.isEmpty)
        #expect(Self.colours(of: address.row).count == 1)
        #expect(Self.colours(of: name.row).count == 1)
        #expect(Self.colours(of: topic.row).count == 2)
        #expect(link.address == "https://example.org/notes")
        #expect(topic.row.hitTest(topic.row.convert(CGPoint(x: link.rect.midX, y: link.rect.midY), to: topic.row.superview)) === topic.row)
        #expect(topic.sent() == [.openLink("https://example.org/notes")])
        #expect(address.sent().isEmpty)
    }
}
