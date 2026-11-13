import AppKit
import Testing

/// The in-process pointer (`PointerPath`) sends what AppKit sends for a path: enter and exit for each area crossed,
/// covered or not, in the order asked; moves to the areas that take them; nothing for what is hidden or scrolled out
/// of sight; and a press reaches the view on top.
@MainActor
@Suite(.serialized)
struct PointerPathTests {
    /// A path from outside across a view, into the part a sibling covers, onto the sibling alone and out: the covered
    /// view gets its enter and exit by geometry, as on screen; exits come before enters, or after when asked; only the
    /// area that tracks moves gets them; a hidden view gets nothing.
    @Test(arguments: PointerPath.Order.allCases)
    func pathCrossesAreasByGeometryInTheOrderAsked(order: PointerPath.Order) {
        // Arrange
        let scene = Scene()
        let pointer = PointerPath(window: scene.window, order: order)

        // Act
        pointer.move(through: [CGPoint(x: 10, y: 10), CGPoint(x: 120, y: 150), CGPoint(x: 220, y: 150)])
        let overlap = scene.log
        scene.log = []
        pointer.move(through: [CGPoint(x: 280, y: 150), CGPoint(x: 330, y: 150), CGPoint(x: 390, y: 10)])
        let leaving = scene.log
        scene.window.close()

        // Assert
        #expect(overlap == ["under entered (120, 150)", "over entered (220, 150)", "over moved (220, 150)"], "\(overlap)")
        #expect(leaving == ["under exited (280, 150)", "over moved (280, 150)", "over moved (330, 150)", "over exited (390, 10)"], "\(leaving)")
    }

    /// One move that leaves one area and enters another sends the exit first, or the enter first when asked.
    @Test(arguments: PointerPath.Order.allCases)
    func oneMoveAcrossTwoAreasSendsThemInTheOrderAsked(order: PointerPath.Order) {
        // Arrange
        let scene = Scene()
        let pointer = PointerPath(window: scene.window, order: order)
        pointer.move(to: CGPoint(x: 120, y: 150))
        scene.log = []

        // Act
        pointer.move(to: CGPoint(x: 330, y: 150))
        let log = scene.log.filter { !$0.contains("moved") }
        scene.window.close()

        // Assert
        let expected = ["under exited (330, 150)", "over entered (330, 150)"]
        #expect(log == (order == .exitsFirst ? expected : expected.reversed()), "\(log)")
    }

    /// A view scrolled out of its clip view gets no enter where it does not show, and a hidden view none at all.
    @Test func whatDoesNotShowIsNotEntered() {
        // Arrange
        let scene = Scene()
        let pointer = PointerPath(window: scene.window)

        // Act
        pointer.move(through: [CGPoint(x: 50, y: 395), CGPoint(x: 50, y: 330), CGPoint(x: 380, y: 380)])
        let log = scene.log
        scene.window.close()

        // Assert
        #expect(log == ["scrolled entered (50, 330)", "scrolled exited (380, 380)"], "\(log)")
    }

    /// A press reaches the view on top: a button over a tracked view is clicked and sends its action; a view with no
    /// control gets its mouse down and up at the point.
    @Test func pressReachesTheViewOnTop() {
        // Arrange
        let scene = Scene()
        let pointer = PointerPath(window: scene.window)

        // Act
        let button = pointer.press(at: CGPoint(x: 320, y: 230))
        let onView = pointer.press(at: CGPoint(x: 60, y: 60))
        let log = scene.log.filter { $0.contains("pressed") || $0.contains("mouse") }
        scene.window.close()

        // Assert
        #expect(button === scene.button)
        #expect(onView === scene.under)
        #expect(log == ["button pressed", "under mouse down (60, 60)", "under mouse up (60, 60)"], "\(log)")
    }
}

/// A window of 400 by 400 points: `under` at (50, 50, 200, 200), `over` on top of it from x 200 to 350 (y 100 to 250)
/// tracking moves too, a button in `over`, a hidden tracked view at the top right, and a tracked view in a scroll view
/// at the top left whose upper part is scrolled out of sight.
@MainActor
private final class Scene: NSObject {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
    var log: [String] = []
    let under: Tracked
    let over: Tracked
    let button = NSButton(title: "Go", target: nil, action: nil)

    override init() {
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        window.contentView = content
        under = Tracked(name: "under", frame: NSRect(x: 50, y: 50, width: 200, height: 200), moves: false)
        over = Tracked(name: "over", frame: NSRect(x: 200, y: 100, width: 150, height: 150), moves: true)
        super.init()
        let hidden = Tracked(name: "hidden", frame: NSRect(x: 360, y: 360, width: 40, height: 40), moves: false)
        hidden.isHidden = true
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 300, width: 100, height: 60))
        let document = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 200))
        let scrolled = Tracked(name: "scrolled", frame: NSRect(x: 0, y: 0, width: 100, height: 200), moves: false)
        document.addSubview(scrolled)
        scroll.documentView = document
        scroll.tile()
        for view in [under, over, hidden, scrolled] {
            view.onEvent = { [weak self] in self?.log.append($0) }
        }
        button.frame = NSRect(x: 100, y: 110, width: 40, height: 30)
        button.target = self
        button.action = #selector(pressed)
        over.addSubview(button)
        for view in [under, over, hidden, scroll] as [NSView] {
            content.addSubview(view)
        }
    }

    @objc func pressed() {
        log.append("button pressed")
    }
}

/// A view that logs the pointer events it gets, with the event's location.
@MainActor
private final class Tracked: NSView {
    let name: String
    let moves: Bool
    var onEvent: (String) -> Void = { _ in }

    init(name: String, frame: NSRect, moves: Bool) {
        self.name = name
        self.moves = moves
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        let options: NSTrackingArea.Options = moves ? [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect] : [.mouseEnteredAndExited, .activeAlways, .inVisibleRect]
        addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self))
    }

    private func note(_ what: String, _ event: NSEvent) {
        onEvent("\(name) \(what) (\(Int(event.locationInWindow.x)), \(Int(event.locationInWindow.y)))")
    }

    override func mouseEntered(with event: NSEvent) { note("entered", event) }
    override func mouseExited(with event: NSEvent) { note("exited", event) }
    override func mouseMoved(with event: NSEvent) { note("moved", event) }
    override func mouseDown(with event: NSEvent) { note("mouse down", event) }
    override func mouseUp(with event: NSEvent) { note("mouse up", event) }
}
