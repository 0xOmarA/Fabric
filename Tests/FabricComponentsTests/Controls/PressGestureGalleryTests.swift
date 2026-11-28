import AppKit
import FabricComponents
import Testing

/// The library's one press rule (B-129): pressed on pointer-down, acting on release inside, cancelled by dragging out.
@MainActor
struct PressGestureGalleryTests {
    /// A press released inside shows the pressed look while down and acts once on release, never on the down.
    @Test func aReleaseInsideActsOnceAfterThePressedLook() {
        // Arrange
        var looks: [Bool] = []
        var actions = 0
        let press = PressGesture(face: { looks.append($0) }) { actions += 1 }

        // Act
        press.down(inside: true)
        let actedOnDown = actions
        let pressedWhileDown = press.isPressed
        press.drag(inside: true)
        press.up(inside: true)

        // Assert
        #expect(actedOnDown == 0 && pressedWhileDown)
        #expect(actions == 1 && !press.isPressed)
        #expect(looks == [true, false])
    }

    /// Dragging out drops the pressed look and cancels the press for good: coming back and releasing inside does nothing.
    @Test func draggingOutCancelsThePressEvenIfThePointerReturns() {
        // Arrange
        var looks: [Bool] = []
        var actions = 0
        let press = PressGesture(face: { looks.append($0) }) { actions += 1 }

        // Act
        press.down(inside: true)
        press.drag(inside: false)
        let pressedOutside = press.isPressed
        press.drag(inside: true)
        press.up(inside: true)

        // Assert
        #expect(!pressedOutside && actions == 0)
        #expect(looks == [true, false])
    }

    /// A press that begins outside or on a disabled control shows nothing and does nothing; cancel drops a press under
    /// way; the keyboard's and VoiceOver's press acts at once with no pressed look.
    @Test func outsideDisabledCancelledAndKeyboardPresses() {
        // Arrange
        var looks: [Bool] = []
        var actions = 0
        let press = PressGesture(face: { looks.append($0) }) { actions += 1 }

        // Act
        press.down(inside: false)
        press.up(inside: true)
        let afterOutside = actions
        press.down(inside: true)
        press.cancel()
        press.up(inside: true)
        let afterCancel = actions
        press.perform()

        // Assert
        #expect(afterOutside == 0 && afterCancel == 0 && actions == 1)
        #expect(looks == [true, false])
    }

    /// A view forwards its real mouse events: down and up inside its bounds act once; up outside does not.
    @Test func forwardedMouseEventsUseTheViewsBounds() throws {
        // Arrange
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        let control = NSView(frame: NSRect(x: 20, y: 20, width: 80, height: 30))
        window.contentView?.addSubview(control)
        var actions = 0
        let press = PressGesture { actions += 1 }
        let event = { (type: NSEvent.EventType, point: NSPoint) throws -> NSEvent in
            try #require(NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1))
        }

        // Act
        press.mouseDown(try event(.leftMouseDown, NSPoint(x: 40, y: 30)), in: control)
        press.mouseUp(try event(.leftMouseUp, NSPoint(x: 50, y: 35)), in: control)
        let inside = actions
        press.mouseDown(try event(.leftMouseDown, NSPoint(x: 40, y: 30)), in: control)
        press.mouseUp(try event(.leftMouseUp, NSPoint(x: 150, y: 80)), in: control)
        press.mouseDown(try event(.leftMouseDown, NSPoint(x: 40, y: 30)), in: control, enabled: false)
        press.mouseUp(try event(.leftMouseUp, NSPoint(x: 40, y: 30)), in: control)

        // Assert
        #expect(inside == 1 && actions == 1)
    }

    /// The three looks of one control side by side: at rest, pressed, and after a drag out cancelled the press.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func theThreeLooksOfAPress(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let dark = appearance == .dark || appearance == .increasedDark
        let root = ActivityCardField(fill: dark ? NSColor(white: 0.13, alpha: 1) : NSColor(white: 0.98, alpha: 1))
        root.frame = NSRect(x: 0, y: 0, width: 300, height: 56)
        let faces = (0..<3).map { index in
            let face = PressFace(dark: dark)
            face.frame = NSRect(x: 12 + CGFloat(index) * 96, y: 14, width: 84, height: 28)
            root.addSubview(face)
            return face
        }

        // Act
        faces[1].press.down(inside: true)
        faces[2].press.down(inside: true)
        faces[2].press.drag(inside: false)
        let bitmap = try #require(ComponentGallery.bitmap(size: root.frame.size, appearance: appearance) { _ in root })
        try RowsGalleryArtifact.write(bitmap, named: "press-gesture-looks", appearance: appearance)

        // Assert
        #expect(faces.map(\.press.isPressed) == [false, true, false])
    }

    /// A capsule that draws darker while its press shows the pressed look.
    private final class PressFace: NSView {
        /// The face's press.
        lazy var press = PressGesture(face: { [weak self] _ in self?.needsDisplay = true }) {}
        /// Whether the face draws for a dark background.
        private let dark: Bool

        /// A face for a light or dark background.
        init(dark: Bool) {
            self.dark = dark
            super.init(frame: .zero)
        }

        /// Faces are made in code.
        required init?(coder: NSCoder) { nil }

        /// The capsule, darker while pressed.
        override func draw(_ dirtyRect: NSRect) {
            let rest = dark ? NSColor(white: 0.30, alpha: 1) : NSColor(white: 0.86, alpha: 1)
            let pressed = dark ? NSColor(white: 0.45, alpha: 1) : NSColor(white: 0.70, alpha: 1)
            (press.isPressed ? pressed : rest).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        }
    }
}
