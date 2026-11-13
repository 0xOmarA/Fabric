import AppKit
import FabricCore
import FabricUI
import Testing

/// The conversation header answers the pointer and the keyboard as C35, 3.7.3 and 3.32.5 say (hover audit batch B7): an
/// unselected tab draws in the selected ink while hovered, the tabs are one key stop that ← → move along and Return
/// chooses, the transparent buttons ring their drawn shape, and the Join pill and the in-call button show `rowHover`
/// over their fill.
@MainActor
struct HeaderPointerTests {
    /// The header of a room, all four tabs, in the dark appearance.
    static func header(call: CallToolbarItem = .hidden) -> ConversationHeaderView {
        let header = ConversationHeaderViewTests.header(showing: ConversationHeaderViewTests.room("!a:example.org", call: call))
        header.appearance = NSAppearance(named: .darkAqua)
        header.layoutSubtreeIfNeeded()
        return header
    }

    /// The tab button for `tab`.
    static func tab(_ tab: HeaderTab, of header: ConversationHeaderView) throws -> HeaderTabButton {
        try #require(zip(header.tabs, HeaderTab.allCases).first { $0.1 == tab }?.0 as? HeaderTabButton)
    }

    /// How many pixels of `view` drawn alone are within a little of `colour`.
    static func pixels(of view: NSView, near colour: NSColor) throws -> Int {
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let target = try #require(colour.usingColorSpace(.sRGB))
        var count = 0
        for x in 0..<rep.pixelsWide {
            for y in 0..<rep.pixelsHigh {
                guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), pixel.alphaComponent > 0.5 else {
                    continue
                }
                if abs(pixel.redComponent - target.redComponent) < 0.06 && abs(pixel.greenComponent - target.greenComponent) < 0.06
                    && abs(pixel.blueComponent - target.blueComponent) < 0.06
                {
                    count += 1
                }
            }
        }
        return count
    }

    /// An unselected tab draws its symbol and label in the selected tab's ink while hovered, and in its own when the
    /// pointer leaves; the selected tab's ink does not change.
    @Test func anUnselectedTabDrawsTheSelectedInkWhileHovered() throws {
        // Arrange
        let header = Self.header()
        let threads = try Self.tab(.threads, of: header)
        let ink = try #require(threads.hoverInk)

        // Act
        let rest = try Self.pixels(of: threads, near: ink)
        threads.pointerHoverChanged(true)
        let hovered = try Self.pixels(of: threads, near: ink)
        threads.pointerHoverChanged(false)
        let left = try Self.pixels(of: threads, near: ink)

        // Assert
        #expect(rest == 0)
        #expect(hovered > 20, "\(hovered) pixels in the hover ink")
        #expect(left == 0)
        #expect(threads.drawnInk == threads.contentTintColor)
    }

    /// The tabs are one key stop: only the selected tab may take the focus from Tab; → moves the focus to the next tab
    /// on screen and ← back, none past either end; Return chooses the focused tab, which becomes the stop.
    @Test func theTabsAreOneStopThatTheArrowsMoveAlongAndReturnChooses() throws {
        // Arrange
        let header = Self.header()
        let window = NSWindow(contentRect: header.frame, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = header
        let messages = try Self.tab(.messages, of: header)
        let threads = try Self.tab(.threads, of: header)
        let files = try Self.tab(.files, of: header)
        var chosen: [HeaderTab] = []
        header.onTab = { chosen.append($0) }

        // Act
        let stops = header.tabs.compactMap { $0 as? HeaderTabButton }.map(\.isChosenTab)
        window.makeFirstResponder(messages)
        messages.keyDown(with: try Self.key(NSRightArrowFunctionKey, code: 124))
        let afterRight = window.firstResponder === threads
        threads.keyDown(with: try Self.key(NSLeftArrowFunctionKey, code: 123))
        let afterLeft = window.firstResponder === messages
        messages.keyDown(with: try Self.key(NSLeftArrowFunctionKey, code: 123))
        let pastStart = window.firstResponder === messages
        let lastNext = files.neighbour(towardsLeft: false)
        window.makeFirstResponder(threads)
        threads.keyDown(with: try Self.key(0x0D, code: 36))
        let stopsAfter = header.tabs.compactMap { $0 as? HeaderTabButton }.map(\.isChosenTab)
        window.close()

        // Assert
        #expect(stops == [true, false, false, false])
        #expect(afterRight)
        #expect(afterLeft)
        #expect(pastStart)
        #expect(lastNext == nil)
        #expect(chosen == [.threads])
        #expect(header.selectedTab == .threads)
        #expect(stopsAfter == [false, true, false, false])
    }

    /// A key-down event of the key `character` (a function key's code point or a plain character) with key code `code`.
    static func key(_ character: Int, code: UInt16) throws -> NSEvent {
        let text = String(try #require(UnicodeScalar(character)))
        return try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    }

    /// The facepile's and the call segment's buttons are transparent, so AppKit has no shape to ring: each rings its
    /// box, the rounded rectangle of its bounds, filled at the middle and clear at the corners, as the title button rings
    /// its 6 pt hover.
    @Test func theTransparentButtonsRingTheShapeTheyDraw() throws {
        // Arrange
        let header = Self.header(call: .menu(.enabled))
        let buttons: [NSButton] = [header.facepileButton, header.callButton, header.titleButton]

        // Act
        let masks = try buttons.map { button in (button.focusRingMaskBounds, try Self.mask(of: button)) }

        // Assert
        for (button, (bounds, mask)) in zip(buttons, masks) {
            #expect(bounds == button.bounds, "\(button)")
            #expect(mask.middle, "\(button) rings nothing at its middle")
            #expect(!mask.corner, "\(button) rings its square corner")
        }
    }

    /// Whether `button`'s focus ring mask fills its middle and its top-left corner pixel.
    static func mask(of button: NSButton) throws -> (middle: Bool, corner: Bool) {
        let host = MaskHost(frame: button.bounds)
        host.button = button
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / max(host.bounds.width, 1)
        let alpha = { (x: CGFloat, y: CGFloat) in rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.alphaComponent ?? 0 }
        return (alpha(host.bounds.width / 2, host.bounds.height / 2) > 0.5, alpha(0, 0) > 0.5)
    }

    /// The Join pill and the in-call button draw their own fill, which covers the box's hover: while the pointer is over
    /// the call box, `rowHover` shows over the fill; it goes when the pointer leaves, and the outlined button keeps the
    /// box's own hover.
    @Test(arguments: [JoinItem(purpose: .answer, enablement: .enabled), JoinItem(purpose: .showCall, enablement: .enabled)])
    func theJoinPillAndInCallButtonShowTheHoverOverTheirFill(_ join: JoinItem) {
        // Arrange
        let header = Self.header(call: .join(join))

        // Act
        let rest = header.callFillHoverShown
        header.callBox.pointerHoverChanged(true)
        let hovered = header.callFillHoverShown
        header.callBox.pointerHoverChanged(false)
        let left = header.callFillHoverShown

        // Assert
        #expect(!rest)
        #expect(hovered)
        #expect(!left)
    }
}

/// A view that draws a button's focus ring mask in black, so a test reads the mask's shape back.
final class MaskHost: NSView {
    /// The button whose mask is drawn.
    var button: NSButton?

    /// The mask, filled in black.
    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.setFill()
        button?.drawFocusRingMask()
    }
}
