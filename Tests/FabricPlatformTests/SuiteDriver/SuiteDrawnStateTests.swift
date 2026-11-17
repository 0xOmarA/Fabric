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
}
