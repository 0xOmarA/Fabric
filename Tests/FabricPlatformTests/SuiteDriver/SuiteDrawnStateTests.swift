import AppKit
import FabricPlatform
import Testing

/// The in-app driver's `drawn` read: a view's layer background, its sublayers' fills and their path boxes, read from the
/// layers (no picture), and a control's view reached from its cell. Row K13 tells the rail's chosen tile by it.
@MainActor
struct SuiteDrawnStateTests {
    /// A layer-backed view with a background and a filled ring larger than the view reads both, and a hidden sublayer
    /// reads hidden.
    @Test func backgroundAndShapesAreReadFromTheLayers() throws {
        // Arrange
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 36, height: 36))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).cgColor
        let ring = CAShapeLayer()
        let outline = CGMutablePath()
        outline.addRect(CGRect(x: -4, y: -4, width: 44, height: 44))
        ring.path = outline
        ring.fillColor = NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 0.5).cgColor
        let hidden = CAShapeLayer()
        hidden.isHidden = true
        view.layer?.addSublayer(ring)
        view.layer?.addSublayer(hidden)

        // Act
        let line = try #require(SuiteDrawnState.read(view, in: []))

        // Assert
        #expect(line["background"] as? [Double] == [1, 0, 0, 1])
        let shapes = try #require(line["sublayers"] as? [[String: Any]])
        #expect(shapes.count == 2)
        #expect(shapes[0]["fill"] as? [Double] == [0, 0, 1, 0.5])
        #expect(shapes[0]["path"] as? [Double] == [-4, -4, 44, 44])
        #expect(shapes[1]["hidden"] as? Bool == true)
    }

    /// A view without a background reads null, and a button's cell leads to the button.
    @Test func noBackgroundReadsNullAndACellLeadsToItsControl() throws {
        // Arrange
        let button = NSButton(frame: NSRect(x: 0, y: 0, width: 36, height: 36))
        button.wantsLayer = true
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        content.addSubview(button)
        window.contentView = content
        let cell = try #require(button.cell)

        // Act
        let line = try #require(SuiteDrawnState.read(cell, in: [window]))
        let lost = SuiteDrawnState.read(cell, in: [])

        // Assert
        #expect(line["class"] as? String == "NSButton")
        #expect(line["background"] is NSNull)
        #expect(lost == nil)
    }

    /// The descendant views are listed with their class, hidden state and layer colours, a hidden one as hidden: row K14
    /// tells a message row's selection bar and ring by them, row C6 a picture's box.
    @Test func descendantViewsAreListed() throws {
        // Arrange
        let row = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 40))
        let bar = NSView(frame: NSRect(x: 0, y: 0, width: 2, height: 40))
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1).cgColor
        let ring = NSView(frame: NSRect(x: 2, y: 2, width: 296, height: 36))
        ring.wantsLayer = true
        ring.layer?.borderWidth = 2
        ring.isHidden = true
        row.addSubview(bar)
        row.addSubview(ring)

        // Act
        let line = try #require(SuiteDrawnState.read(row, in: []))

        // Assert
        let views = try #require(line["views"] as? [[String: Any]])
        #expect(views.count == 2)
        #expect(views[0]["background"] as? [Double] == [0, 1, 0, 1])
        #expect(views[0]["hidden"] as? Bool == false)
        #expect(views[1]["hidden"] as? Bool == true)
        #expect(views[1]["borderWidth"] as? Double == 2)
    }

    /// An element inside a table row answers the row view's own look as `row`: its background and its views (row K14
    /// reads a chosen message's fill, selection bar and ring there, on the row view around the message's element); an
    /// element in no row answers none.
    @Test func anElementInATableRowAnswersTheRowsLook() throws {
        // Arrange
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        let content = try #require(window.contentView)
        let row = NSTableRowView(frame: NSRect(x: 0, y: 0, width: 300, height: 40))
        row.wantsLayer = true
        row.layer?.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).cgColor
        let bar = NSView(frame: NSRect(x: 0, y: 0, width: 2, height: 40))
        bar.wantsLayer = true
        bar.layer?.backgroundColor = NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1).cgColor
        let cell = NSView(frame: NSRect(x: 10, y: 0, width: 280, height: 40))
        let element = NSView(frame: cell.bounds)
        cell.addSubview(element)
        row.addSubview(bar)
        row.addSubview(cell)
        content.addSubview(row)
        let outside = NSView(frame: NSRect(x: 0, y: 50, width: 300, height: 40))
        content.addSubview(outside)

        // Act
        let inRow = try #require(SuiteDrawnState.read(element, in: [window]))
        let alone = try #require(SuiteDrawnState.read(outside, in: [window]))

        // Assert
        let look = try #require(inRow["row"] as? [String: Any])
        let views = try #require(look["views"] as? [[String: Any]])
        #expect(look["class"] as? String == "NSTableRowView")
        #expect(look["background"] as? [Double] == [1, 0, 0, 1])
        #expect(views.contains { $0["background"] as? [Double] == [0, 1, 0, 1] })
        #expect((inRow["views"] as? [[String: Any]])?.isEmpty == true)
        #expect(alone["row"] == nil)
    }

    /// A text field's runs drawn with a background colour are its marks, with their place and text; a field with none
    /// lists none.
    @Test func markedRunsOfTextFieldsAreRead() throws {
        // Arrange
        let card = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 40))
        let body = NSTextField(labelWithString: "")
        let text = NSMutableAttributedString(string: "we search daily")
        text.addAttribute(.backgroundColor, value: NSColor.yellow, range: NSRange(location: 3, length: 6))
        body.attributedStringValue = text
        let plain = NSTextField(labelWithString: "Word room")
        card.addSubview(body)
        card.addSubview(plain)

        // Act
        let fields = try #require(SuiteDrawnState.marks(card, in: []))

        // Assert
        #expect(fields.count == 2)
        #expect(fields[0]["text"] as? String == "we search daily")
        let marked = try #require(fields[0]["marked"] as? [[String: Any]])
        #expect(marked.count == 1)
        #expect(marked[0]["start"] as? Int == 3 && marked[0]["length"] as? Int == 6 && marked[0]["text"] as? String == "search")
        #expect((fields[1]["marked"] as? [[String: Any]])?.isEmpty == true)
    }
}
