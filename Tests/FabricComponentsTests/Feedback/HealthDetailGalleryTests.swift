import AppKit
import FabricComponents
import Testing

/// The C36 detail card's explanation, overflow list, anchor and dismissal.
@MainActor
struct HealthDetailGalleryTests {
    /// The two things a footer detail card presents.
    enum Variant: CaseIterable, Sendable {
        /// The full wording of one line.
        case explanation
        /// The rows behind the overflow control.
        case lines
    }

    /// The detail remains 8 pt from its row and gives Escape back to the original keyboard target.
    @Test(arguments: Variant.allCases, ComponentGalleryAppearance.allCases)
    func overlayKeepsItsCardInsideAndReturnsFocus(_ variant: Variant, _ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let frame = CGRect(x: 0, y: 0, width: 700, height: 400)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = Host(frame: frame)
        let focus = FocusOrigin()
        window.contentView = host
        host.addSubview(focus)
        window.makeFirstResponder(focus)
        let anchor = CGRect(x: 30, y: 250, width: 110, height: 20)
        let words = "Your server is preparing your messages. This operation can take a few moments."
        let rows = [Self.line("Offline"), Self.line("Waiting for the server")]
        let body = variant == .explanation
            ? HealthDetailBody(sentence: words, font: .systemFont(ofSize: HealthDetailBody.sentenceSize), ink: .labelColor)
            : HealthDetailBody(rows: rows)
        let content = NSViewController()
        content.view = body
        var closed = 0
        let surface = HealthDetailSurface(content: content, label: "Details", look: { _ in .init(fill: .windowBackgroundColor, edge: .separatorColor) }) { _ in
            closed += 1
        }

        // Act
        surface.mount(in: window, over: host, beside: anchor)
        let bitmap = try #require(ComponentGallery.bitmap(size: frame.size, appearance: appearance) { _ in surface })
        try FrameGalleryPicture.write(bitmap, named: "health-detail-\(variant)-\(appearance)")
        let placed = surface.card.frame
        let ownsFocus = window.firstResponder === surface
        let outside = surface.hitTest(CGPoint(x: 8, y: 8))
        let backdropPoint = surface.convert(CGPoint(x: placed.minX - 1, y: placed.midY), to: nil)
        let cardPoint = surface.convert(CGPoint(x: placed.minX + 1, y: placed.midY), to: nil)
        let down = try Self.pointer(.leftMouseDown, at: backdropPoint)
        surface.mouseDown(with: down)
        let stayedOnPress = !surface.isClosed && closed == 0
        surface.mouseUp(with: try Self.pointer(.leftMouseUp, at: cardPoint))
        let stayedAfterDrag = !surface.isClosed && closed == 0 && window.firstResponder === surface
        if variant == .explanation {
            surface.cancelOperation(nil)
        } else {
            surface.mouseDown(with: down)
            surface.mouseUp(with: try Self.pointer(.leftMouseUp, at: backdropPoint))
        }
        let dismissedByTrigger = surface.isClosed
        surface.close()

        // Assert
        #expect(bitmap.pixelsWide == 1_400)
        #expect(placed.minX == anchor.maxX + 8 && placed.maxY == anchor.maxY)
        #expect(placed.width == 320 && frame.contains(placed))
        #expect(surface.card.layer?.borderWidth == 1 && surface.card.layer?.cornerRadius == 8)
        #expect(surface.card.accessibilityRole() == .group && surface.card.accessibilityLabel() == "Details")
        #expect(outside === surface && ownsFocus)
        #expect(stayedOnPress && stayedAfterDrag && dismissedByTrigger)
        #expect(window.firstResponder === focus && closed == 1 && surface.isClosed)
        #expect(!host.subviews.contains(where: { $0 === surface }))
        switch variant {
        case .explanation:
            let sentence = try #require(body.subviews.first as? NSTextField)
            #expect(sentence.stringValue == words && !sentence.isSelectable)
            #expect(sentence.font?.pointSize == 15 && sentence.frame.height > 20)
            #expect(sentence.frame.origin == CGPoint(x: 16, y: 16))
            #expect(sentence.frame.maxY + 16 == placed.height)
        case .lines:
            #expect(rows.first?.frame.minY == 6)
            #expect(rows.last?.frame.maxY == placed.height - 6)
        }
    }

    /// Fraction and wording advance inside the same detail row and do not reparent it.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func progressChangesInPlaceWhileDetailsAreRead(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 12.5)
        let look = StatusLineLook(track: .separatorColor, progress: .labelColor)
        let row = StatusLineView(
            text: "Updating your messages… 42%", glyph: .waiting, attributes: [.font: font], font: font,
            progress: 0.421, look: { _ in look }, reducesMotion: { true })
        let body = HealthDetailBody(rows: [row])
        let size = body.frame.size
        _ = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in body })
        let initial = row.barFillWidth
        let track = try #require(row.barTrackWidth)

        // Act
        row.updateProgress(0.422, text: "Updating your messages… 42%")
        body.installRows([row])
        row.layoutSubtreeIfNeeded()
        let before = row.barFillWidth
        row.updateProgress(0.521, text: "Updating your messages… 52%")
        let updated = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in body })

        // Assert
        #expect(updated.pixelsWide == 640)
        #expect(body.subviews.first === row && body.frame.size == size)
        #expect(initial == (track * 0.421).rounded() && before == (track * 0.422).rounded())
        #expect(row.barFillWidth == (track * 0.521).rounded())
        #expect(row.label.stringValue == "Updating your messages… 52%" && row.accessibilityLabel() == row.label.stringValue)
    }

    /// The event goes directly to the offscreen backdrop.
    private static func pointer(_ type: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    /// A status row with the native text and no optional control.
    private static func line(_ words: String) -> StatusLineView {
        let font = NSFont.systemFont(ofSize: 12.5)
        let look = StatusLineLook(track: .separatorColor, progress: .labelColor, glyphTint: .secondaryLabelColor)
        return StatusLineView(
            text: words, glyph: .waiting, attributes: [.font: font], font: font,
            look: { _ in look }, reducesMotion: { true })
    }

    /// The footer aligns to the bottom edge in the host's top-down coordinates.
    private final class Host: NSView {
        /// Y increases down the card.
        override var isFlipped: Bool { true }
    }

    /// Focusable native anchor without a default keyboard action.
    private final class FocusOrigin: NSView {
        /// The native window can restore first responder to the anchor.
        override var acceptsFirstResponder: Bool { true }
    }
}
