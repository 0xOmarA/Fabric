import AppKit
import FabricTestScratchTesting
import FabricTestViews
import Testing

@testable import FabricUI

/// A menu card takes the keyboard as Slack's menus do: it is the window's first responder while it shows and gives the
/// keyboard back when it closes, and Escape handed to the window closes it wherever the window's keyboard is.
@MainActor
@Suite(.serialized)
struct MenuCardKeyboardTests {
    /// A window whose content holds a text field, which has the keyboard, and a plain view to open cards from.
    static func scene() -> (window: ShellWindow, field: NSTextField, anchor: NSView) {
        let window = ShellWindow(size: NSSize(width: 900, height: 600))
        window.isReleasedWhenClosed = false
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 900, height: 600))
        window.contentView = content
        let field = NSTextField(frame: CGRect(x: 20, y: 20, width: 200, height: 22))
        content.addSubview(field)
        let anchor = NSView(frame: CGRect(x: 300, y: 400, width: 28, height: 28))
        content.addSubview(anchor)
        window.makeFirstResponder(field)
        return (window, field, anchor)
    }

    /// In AppKit’s two-point overlap both menus can receive one event. A turn down the parent still switches rows immediately.
    @Test(arguments: [CGFloat(44), 838])
    func directRouteIntoASubmenuCrossesAnotherRowWithoutClosingIt(anchorX: CGFloat) throws {
        // Arrange
        let (window, _, anchor) = Self.scene()
        defer { window.close() }
        anchor.frame.origin.x = anchorX
        let menu = Self.menu()
        let parent = try checked(0, of: menu.items, "submenu parent")
        parent.submenu = Self.menu()
        let card = try #require(MenuCard.show(menu, from: anchor))
        defer { card.close(.cancelled) }
        let view = card.view
        var wait: (@MainActor () -> Void)?
        var grace: TimeInterval?
        view.scheduleHover = { delay, fire in
            grace = delay
            wait = fire
        }
        let first = view.drawnFrame(ofItem: 0)
        let second = view.drawnFrame(ofItem: 1)
        func move(_ point: CGPoint) throws {
            let event = try #require(NSEvent.mouseEvent(
                with: .mouseMoved, location: view.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
            view.mouseMoved(with: event)
        }
        let origin = CGPoint(x: first.midX, y: first.midY)

        // Act
        try move(origin)
        let child = try #require(view.submenuCard)
        let edge = view.convert(child.bounds, from: child)
        let next = CGPoint(x: edge.midX > origin.x ? first.maxX - 30 : first.minX + 30, y: second.minY + 2)
        try move(next)

        // Assert
        #expect(view.highlighted == 0)
        #expect(view.submenuCard === child)
        #expect(grace == MotionToken.quick.seconds)
        let abandoned = try #require(wait)
        let overlap = CGPoint(x: edge.midX > origin.x ? edge.minX + 1 : edge.maxX - 1, y: second.midY)
        try move(overlap)
        try move(overlap)
        abandoned()
        #expect(view.submenuCard === child)
        try move(origin)
        try move(next)
        try move(CGPoint(x: next.x, y: second.midY))
        #expect(view.highlighted == 1)
        #expect(view.submenuCard == nil)
        try move(origin)
        try move(next)
        #expect(view.highlighted == 0)
        let settle = try #require(wait)
        settle()
        #expect(view.highlighted == 1)
        #expect(view.submenuCard == nil)
    }

    /// A menu of two items.
    static func menu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        ["Photos…", "Stickers"].forEach { menu.addItem(NSMenuItem(title: $0, action: Selector(("chooseSample:")), keyEquivalent: "")) }
        return menu
    }

    @Test func menuEdgesPageKeysAndTypedNamesSkipDisabledItems() throws {
        // Arrange
        let (window, _, anchor) = Self.scene()
        defer { window.close() }
        let menu = Self.menu()
        menu.items.first?.isEnabled = false
        for number in 1...45 {
            menu.addItem(NSMenuItem(title: "Member \(number)", action: nil, keyEquivalent: ""))
        }
        menu.addItem(NSMenuItem(title: "Hide alerts", action: nil, keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "History", action: nil, keyEquivalent: ""))
        menu.addItem(.separator())
        let card = try #require(MenuCard.show(menu, from: anchor))
        defer { card.close(.cancelled) }
        func press(_ code: UInt16, _ text: String) throws {
            let event = try Self.key(code, text, in: window)
            #expect(card.view.key(event))
        }

        // Act
        try press(119, "\u{F72B}")

        // Assert
        #expect(card.view.highlighted == menu.numberOfItems - 2)
        try press(115, "\u{F729}")
        #expect(card.view.highlighted == 1)
        try press(121, "\u{F72D}")
        let next = try #require(card.view.highlighted)
        #expect(next > 2 && !card.view.drawnFrame(ofItem: next).isEmpty)
        try press(116, "\u{F72C}")
        #expect((card.view.highlighted ?? next) < next)
        try press(4, "h")
        try press(34, "i")
        try press(1, "s")
        #expect(card.view.highlighted == menu.numberOfItems - 2)
        #expect(card.isShown)
    }

    @Test func aSecondEscapeDismissesTheMenuAfterLeavingAChild() throws {
        // Arrange
        let (window, _, anchor) = Self.scene()
        defer { window.close() }
        let menu = Self.menu()
        let parent = try checked(0, of: menu.items, "submenu parent")
        parent.submenu = Self.menu()
        let card = try #require(MenuCard.show(menu, from: anchor))
        defer { card.close(.cancelled) }

        // Act
        _ = card.view.key(try Self.key(125, "\u{F701}", in: window))
        _ = card.view.key(try Self.key(124, "\u{F703}", in: window))

        // Assert
        #expect(card.view.submenuCard != nil)
        _ = card.view.key(try Self.key(53, "\u{1B}", in: window))
        #expect(card.isShown && card.view.submenuCard == nil)
        #expect(card.view.highlighted == 0)
        _ = card.view.key(try Self.key(53, "\u{1B}", in: window))
        #expect(!card.isShown)
    }

    @Test func inactiveContextMenuTakesFirstClickOnlyOnEnabledOrdinaryRows() throws {
        // Arrange
        let (window, _, anchor) = Self.scene()
        defer { window.close() }
        let menu = Self.menu()
        let ordinary = try checked(0, of: menu.items, "ordinary command")
        let destructive = try checked(1, of: menu.items, "destructive command")
        destructive.identifier = MenuCard.destructive
        let card = try #require(MenuCard.show(menu, from: anchor, placement: .at(.zero)))
        defer { card.close(.cancelled) }

        // Act
        func accepts(_ index: Int) throws -> Bool {
            let row = card.view.drawnFrame(ofItem: index)
            let point = card.view.convert(CGPoint(x: row.midX, y: row.midY), to: nil)
            let event = try #require(NSEvent.mouseEvent(
                with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            return card.view.acceptsFirstMouse(for: event)
        }

        // Assert
        #expect(try accepts(0))
        #expect(try !accepts(1))
        ordinary.isEnabled = false
        #expect(try !accepts(0))
    }

    /// A key-down of `code` with `characters` for `window`.
    static func key(_ code: UInt16, _ characters: String, in window: NSWindow) throws -> NSEvent {
        try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    /// The open card is the first responder and ↓ sent to the window highlights its first item; Escape closes it and the
    /// field has the keyboard again.
    @Test func anOpenCardTakesTheKeyboardAndGivesItBackOnEscape() throws {
        // Arrange
        let (window, field, anchor) = Self.scene()

        // Act
        let card = try #require(MenuCard.show(Self.menu(), from: anchor))
        let tookKeyboard = window.firstResponder === card.view
        window.sendEvent(try Self.key(125, "\u{F701}", in: window))
        let highlighted = card.view.highlighted
        window.sendEvent(try Self.key(53, "\u{1B}", in: window))
        let shown = card.isShown
        let back = window.firstResponder === field.currentEditor() || window.firstResponder === field
        window.close()

        // Assert
        #expect(tookKeyboard)
        #expect(highlighted == 0)
        #expect(!shown && back)
    }

    /// An open card cannot keep receiving input outside the resized window or reappear on expanding it.
    @Test func resizingDismissesTheCardAndReturnsFocus() throws {
        let (window, field, anchor) = Self.scene()
        defer { window.close() }
        let card = try #require(MenuCard.show(Self.menu(), from: anchor))
        #expect(window.firstResponder === card.view)
        window.setContentSize(NSSize(width: 480, height: 480))
        #expect(!card.isShown)
        #expect(window.firstResponder === field.currentEditor() || window.firstResponder === field)
        window.setContentSize(NSSize(width: 900, height: 600))
        #expect(MenuCard.showing(in: window) == nil)
        let detached = ViewTreeIsland.isDetached(card.view)
        #expect(detached)
    }

    /// With the keyboard moved elsewhere in the window while the card shows, Escape handed to the window still closes it,
    /// and the keyboard stays where it went.
    @Test func escapeClosesTheCardWhereverTheWindowsKeyboardIs() throws {
        // Arrange
        let (window, field, anchor) = Self.scene()
        let card = try #require(MenuCard.show(Self.menu(), from: anchor))

        // Act
        window.makeFirstResponder(field)
        window.sendEvent(try Self.key(53, "\u{1B}", in: window))
        let shown = card.isShown
        let stayed = window.firstResponder === field.currentEditor() || window.firstResponder === field
        window.close()

        // Assert
        #expect(!shown && stayed)
    }
}
