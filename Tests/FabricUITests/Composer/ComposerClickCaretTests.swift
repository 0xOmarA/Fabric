import AppKit
import FabricUI
import Testing

/// A click in the message box puts a visible caret where it lands, at once (the owner's report on his release build: "Sometimes
/// when I click into the composer, the cursor doesn't appear. I need to type a letter for the cursor to appear."). The
/// clicks are real `NSEvent`s, and AppKit's own hit test picks the view each goes to, in a
/// window that is key and in one that is not (the click that brings Fabric to the front); the assertions read what
/// AppKit reports: the first responder, the selected range, whether the text view draws its insertion point, and the
/// insertion point's rectangle inside the box. The click goes by AppKit's own steps (`click(_:at:)`), not
/// `NSApp.sendEvent`, which would activate the test process in a window that is not key.
///
/// The causes these tests pin: the placeholder label lay over the empty box's first line and kept the click; a click
/// in the box's padding went nowhere; the text view refused the first click into an inactive window. In each, the click
/// left the focus where it was, and the first key typed reached the timeline, which hands typing to the box: then the
/// caret appeared.
@MainActor
@Suite(.serialized)
struct ComposerClickCaretTests {
    /// A window with a window number (so `NSApp.sendEvent` delivers to it) that is never put on screen, whose key state
    /// the test sets: AppKit asks `isKeyWindow`, and a request to order it in or make it key only records that it is key
    /// now, as the click that activates a window does.
    final class ClickWindow: NSWindow {
        /// Whether the window is key.
        var key: Bool

        /// A 900 × 300 window, key or not.
        init(key: Bool) {
            self.key = key
            super.init(contentRect: CGRect(x: 0, y: 0, width: 900, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
            isReleasedWhenClosed = false
        }

        /// The test's key state.
        override var isKeyWindow: Bool {
            key
        }

        /// It can be key.
        override var canBecomeKey: Bool {
            true
        }

        /// Becomes key without ordering anything on screen.
        override func makeKeyAndOrderFront(_ sender: Any?) {
            key = true
        }

        /// Becomes key without ordering anything on screen.
        override func makeKey() {
            key = true
        }

        /// Never on screen.
        override func orderFront(_ sender: Any?) {}

        /// Never on screen.
        override func orderFrontRegardless() {}

        /// Never on screen.
        override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {}
    }

    /// A box showing a fresh composer holding `text`, in a window that is key or not; the focus starts elsewhere (a view
    /// standing for the timeline), as when the person was reading.
    static func box(text: String = "", key: Bool) -> (window: ClickWindow, fixture: ComposerControllerFixture, surface: ComposerSurfaceView, elsewhere: NSView) {
        let window = ClickWindow(key: key)
        let fixture = ComposerControllerFixture()
        fixture.controller.window = window
        let surface = ComposerSurfaceTests.surface(fixture)
        let elsewhere = FocusableView(frame: CGRect(x: 0, y: 200, width: 900, height: 100))
        window.contentView?.addSubview(elsewhere)
        window.contentView?.addSubview(surface)
        if !text.isEmpty {
            fixture.type(text)
        }
        ComposerSurfaceTests.lay(surface)
        window.makeFirstResponder(elsewhere)
        return (window, fixture, surface, elsewhere)
    }

    /// Clicks at `point` (window coordinates) by AppKit's own steps, without an event loop (a test process never runs
    /// one: pumping its events can quit the process, and a mouse-down in a window that is not key makes AppKit activate
    /// the application, which a test on a Mac someone works at must never do): the window's content view picks the view
    /// by `hitTest`, as `NSWindow.sendEvent` does; in a window that is not key the click goes on only when that view
    /// `acceptsFirstMouse`, AppKit's rule for the click that brings a window forward; the view becomes the first responder
    /// when it `acceptsFirstResponder`, AppKit's step before it hands the view the mouse-down; a text view then puts its
    /// caret at `characterIndexForInsertion(at:)`, what its mouse-down does for one click; the box's own surface gets the
    /// mouse-down itself. Returns the class of the view the click went to, or nil when the window kept it.
    @discardableResult
    static func click(_ window: ClickWindow, at point: CGPoint) throws -> String? {
        let down = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        // The content view fills the window from its origin, so a window point is a point of its superview, which is
        // what `hitTest` takes.
        let content = try #require(window.contentView)
        guard let hit = content.hitTest(point) else {
            return nil
        }
        let wasKey = window.isKeyWindow
        window.key = true
        guard wasKey || hit.acceptsFirstMouse(for: down) else {
            // The click only brings the window forward.
            return nil
        }
        if hit.acceptsFirstResponder, window.firstResponder !== hit {
            window.makeFirstResponder(hit)
        }
        if let text = hit as? NSTextView {
            if window.firstResponder === text {
                text.setSelectedRange(NSRange(location: text.characterIndexForInsertion(at: text.convert(point, from: nil)), length: 0))
            }
        } else if hit is ComposerBoxContentView {
            hit.mouseDown(with: down)
        }
        // Any other view's mouse-down is not played: a label passes it up the responder chain to the text view's own
        // mouse-down, whose tracking loop needs an event loop, and which never makes the text view the first responder
        // (AppKit's window does that, above, only for the view hit). The focus is decided by then.
        return String(describing: type(of: hit))
    }

    /// The middle of `view` in window coordinates.
    static func centre(of view: NSView) -> CGPoint {
        view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    /// What AppKit reports of the box after a click.
    struct Caret {
        /// The text view is the first responder.
        let focused: Bool
        /// The selection.
        let selection: NSRange
        /// The text view would draw its insertion point now.
        let drawn: Bool
        /// The insertion point's rectangle, non-empty and inside the box's glass.
        let insideBox: Bool
    }

    /// What AppKit reports of the box.
    static func caret(_ box: (window: ClickWindow, fixture: ComposerControllerFixture, surface: ComposerSurfaceView, elsewhere: NSView)) -> Caret {
        let view = box.fixture.controller.textView
        let glass = box.surface.glass.convert(box.surface.glass.bounds, to: nil)
        let rect = view.caretRect().map { view.convert($0, to: nil) }
        // A caret is a line with no width, which `CGRect.isEmpty` calls empty: it must have a height and lie in the box.
        let inside = rect.map { $0.height > 0 && $0.minX >= glass.minX && $0.maxX <= glass.maxX && $0.minY >= glass.minY && $0.maxY <= glass.maxY } ?? false
        let focused = box.window.firstResponder === view
        return Caret(focused: focused, selection: view.selectedRange(), drawn: focused && view.shouldDrawInsertionPoint, insideBox: inside)
    }

    /// A click on the empty box's placeholder ("Message #design-review") puts the caret in the text, drawn, inside the
    /// box: the placeholder is drawn only, and the click reaches the text under it. Key and not key.
    @Test(arguments: [true, false])
    func clickOnThePlaceholderPutsTheCaretInTheBox(key: Bool) throws {
        // Arrange
        let box = Self.box(key: key)

        // Act
        let hit = try Self.click(box.window, at: Self.centre(of: box.surface.placeholderField))
        let caret = Self.caret(box)
        box.window.close()

        // Assert
        #expect(hit == "ComposerTextView")
        #expect(caret.focused)
        #expect(caret.selection == NSRange(location: 0, length: 0))
        #expect(caret.drawn)
        #expect(caret.insideBox)
    }

    /// A click inside written text, the first click into a window that was not key, puts the caret between the letters
    /// it landed between, and typing goes there.
    @Test(arguments: [true, false])
    func clickInTextPutsTheCaretWhereItLands(key: Bool) throws {
        // Arrange
        let box = Self.box(text: "hello world", key: key)
        let view = box.fixture.controller.textView
        view.setSelectedRange(NSRange(location: 5, length: 0))
        let between = try #require(view.caretRect())
        let point = view.convert(CGPoint(x: between.midX, y: between.midY), to: nil)
        view.setSelectedRange(NSRange(location: 11, length: 0))

        // Act
        let hit = try Self.click(box.window, at: point)
        let caret = Self.caret(box)
        box.fixture.type(",")
        box.window.close()

        // Assert
        #expect(hit == "ComposerTextView")
        #expect(caret.focused)
        #expect(caret.selection == NSRange(location: 5, length: 0))
        #expect(caret.drawn)
        #expect(caret.insideBox)
        #expect(view.string == "hello, world")
    }

    /// A click in the box's padding, outside the text and its controls, puts the caret at the end of the text.
    @Test(arguments: [true, false])
    func clickInTheBoxPaddingPutsTheCaretAtTheEnd(key: Bool) throws {
        // Arrange
        let box = Self.box(text: "hello", key: key)
        let glass = box.surface.glass.convert(box.surface.glass.bounds, to: nil)
        // 4 pt inside the box's leading edge, halfway down: the padding before the text, where no control is.
        let point = CGPoint(x: glass.minX + 4, y: glass.midY)

        // Act
        let hit = try Self.click(box.window, at: point)
        let caret = Self.caret(box)
        box.window.close()

        // Assert
        #expect(hit != nil)
        #expect(caret.focused)
        #expect(caret.selection == NSRange(location: 5, length: 0))
        #expect(caret.drawn)
        #expect(caret.insideBox)
    }

    /// After a send the box keeps the focus and its caret, drawn at the start of the emptied text.
    @Test func afterSendingTheCaretStaysInTheBox() throws {
        // Arrange
        let box = Self.box(key: true)
        try Self.click(box.window, at: Self.centre(of: box.surface.placeholderField))
        box.fixture.type("sent")

        // Act
        box.fixture.pressReturn()
        ComposerSurfaceTests.lay(box.surface)
        let caret = Self.caret(box)
        box.window.close()

        // Assert
        #expect(caret.focused)
        #expect(caret.selection == NSRange(location: 0, length: 0))
        #expect(caret.drawn)
        #expect(caret.insideBox)
    }

    /// A window that goes behind and comes back to the front keeps the box's focus and its caret where it was, inside the
    /// box. (Whether AppKit blinks the caret in a window that is not key is not readable in a test window: the text view's
    /// `shouldDrawInsertionPoint` answers the same either way there.)
    @Test func caretStaysWhenTheWindowComesBackToTheFront() throws {
        // Arrange
        let box = Self.box(key: true)
        try Self.click(box.window, at: Self.centre(of: box.surface.placeholderField))

        // Act
        box.window.key = false
        let behind = Self.caret(box)
        box.window.key = true
        let front = Self.caret(box)
        box.window.close()

        // Assert
        #expect(behind.focused && behind.selection == NSRange(location: 0, length: 0))
        #expect(front.focused && front.drawn && front.insideBox && front.selection == NSRange(location: 0, length: 0))
    }

    /// Where the first line's caret stands in the box, against Slack's box (DESIGN.md 3.11.3: a 22 pt line whose top is
    /// 9 pt under the box's top edge, or 8 pt under the formatting bar): centred on the line's middle within 1 pt, in an
    /// empty box and after "Hg"; the numbers are printed for the report.
    @Test func firstLineCaretIsCentredOnTheLine() throws {
        // Arrange
        let box = Self.box(key: true)
        let view = box.fixture.controller.textView
        box.window.makeFirstResponder(view)
        let glass = box.surface.glass

        // Act
        let empty = try #require(view.caretRect())
        let emptyInGlass = glass.convert(view.convert(empty, to: nil), from: nil)
        box.fixture.type("Hg")
        ComposerSurfaceTests.lay(box.surface)
        let typed = try #require(view.caretRect())
        let typedInGlass = glass.convert(view.convert(typed, to: nil), from: nil)
        let top = { (rect: CGRect) in glass.isFlipped ? rect.minY : glass.bounds.height - rect.maxY }
        let font = try #require(view.typingAttributes[.font] as? NSFont)
        let middle = ComposerLayout.textTop(under: box.surface.fillRows) + ComposerLayout.lineHeight / 2
        print("composer caret: empty top \(top(emptyInGlass)) height \(emptyInGlass.height); typed top \(top(typedInGlass)) height \(typedInGlass.height); "
            + "font \(font.fontName) \(font.pointSize) ascender \(font.ascender) descender \(font.descender); line middle \(middle)")
        box.window.close()

        // Assert
        #expect(abs(top(emptyInGlass) + emptyInGlass.height / 2 - middle) <= 1)
        #expect(abs(top(typedInGlass) + typedInGlass.height / 2 - middle) <= 1)
        #expect(emptyInGlass.height > 0 && abs(emptyInGlass.height - typedInGlass.height) <= 1)
    }
}

/// A view that takes the keyboard focus, standing for the timeline the person was reading.
private final class FocusableView: NSView {
    /// It takes the focus.
    override var acceptsFirstResponder: Bool {
        true
    }
}
