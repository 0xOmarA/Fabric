import AppKit
import FabricComponents
import Testing

/// Clear targets leave the drawn transcript ink visible while routing the right input to each region.
@MainActor
struct MessageOverlayTargetGalleryTests {
    /// A timestamp can become a link, file activation still belongs to its row, and inline details only show a tooltip.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func clearTargetsKeepTheirInputAndAccessibilityRoles(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 260, height: 100)
        let host = NSView(frame: CGRect(origin: .zero, size: size))
        let date = NSTextField(labelWithString: "9:41 AM")
        let file = NSTextField(labelWithString: "Catalogue.pdf")
        let inline = NSTextField(labelWithString: "See the photo from the library.")
        date.frame = CGRect(x: 16, y: 70, width: 75, height: 18)
        file.frame = CGRect(x: 16, y: 45, width: 130, height: 18)
        inline.frame = CGRect(x: 16, y: 20, width: 218, height: 18)
        for label in [date, file, inline] { host.addSubview(label) }
        var deferred: (@MainActor () -> Void)?
        let time = MessageOverlayTarget(role: .timestamp(afterAnswering: { deferred = $0 }), tracking: GalleryMessageTargetTracking())
        let media = MessageOverlayTarget(role: .media, tracking: GalleryMessageTargetTracking())
        let tooltip = PassThroughView.tooltip(frame: inline.frame)
        time.frame = date.frame
        time.toolTip = "Sunday, November 22 at 9:41 AM"
        media.frame = file.frame
        tooltip.toolTip = "Library entrance"
        for view in [time, media, tooltip] { host.addSubview(view) }
        var openedTime = 0
        var openedMedia = 0
        media.onActivate = { openedMedia += 1 }
        let mediaPoint = CGPoint(x: file.frame.midX, y: file.frame.midY)
        let press = try Self.mouse(.leftMouseDown, at: mediaPoint)
        let release = try Self.mouse(.leftMouseUp, at: mediaPoint)
        let draggedOut = try Self.mouse(.leftMouseUp, at: CGPoint(x: file.frame.maxX + 4, y: mediaPoint.y))
        let timePoint = CGPoint(x: time.frame.midX, y: time.frame.midY)
        let inlinePoint = CGPoint(x: inline.frame.midX, y: inline.frame.midY)

        // Act
        let unlinked = host.hitTest(timePoint)
        let unlinkedAccessible = time.isAccessibilityElement()
        time.onActivate = { openedTime += 1 }
        date.textColor = .linkColor
        let linked = host.hitTest(timePoint)
        let answered = time.accessibilityPerformPress()
        let beforeAnswer = openedTime
        deferred?()
        let fileHit = host.hitTest(mediaPoint)
        media.mouseDown(with: press)
        let whileHeld = openedMedia
        media.mouseUp(with: release)
        media.mouseDown(with: press)
        media.mouseUp(with: draggedOut)
        let inlineHit = host.hitTest(inlinePoint)
        host.wantsLayer = true
        NSAppearance(named: appearance.appearance)?.performAsCurrentDrawingAppearance {
            host.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        }
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })
        try MessageGalleryPictures.save(bitmap, as: "message-overlay-targets-\(appearance)")

        // Assert
        #expect(unlinked === date && !unlinkedAccessible)
        #expect(linked === time && answered && beforeAnswer == 0 && openedTime == 1)
        #expect(fileHit === media && !media.isAccessibilityElement() && whileHeld == 0 && openedMedia == 1)
        #expect(inlineHit === inline && tooltip.toolTip == "Library entrance" && !tooltip.isAccessibilityElement())
    }

    /// Creates an event at an offscreen target's position.
    private static func mouse(_ kind: NSEvent.EventType, at point: CGPoint) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: kind, location: point, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }
}

/// A gallery tracker that uses the same release state as the transcript.
@MainActor
private final class GalleryMessageTargetTracking: MessageTargetTracking {
    /// The target's action is available.
    var acts: () -> Bool = { false }
    /// The current native press.
    private var click = ClickRelease()

    /// Offscreen placement does not need a window.
    func attach(to view: NSView) {}

    /// There is no native pointer to follow offscreen.
    func install(on view: NSView) {}

    /// Records an available press.
    func press(_ event: NSEvent, in view: NSView) {
        click.press(inside: acts())
    }

    /// Routes an inside release using the shared pressed state.
    func release(_ event: NSEvent, in view: NSView, perform: () -> Void) {
        if click.release(inside: acts() && view.bounds.contains(view.convert(event.locationInWindow, from: nil))) {
            perform()
        }
    }
}
