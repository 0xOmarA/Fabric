import AppKit
import FabricPlatform
import FabricUI
import Testing

/// A menu a control builds in its action (the call window's More, a pop-up a press assembles) is reached by the
/// acceptance driver's in-app backend in a test copy: the presenter keeps it instead of popping it up, since a copy is
/// never frontmost and a pop-up there tracks until it quits, and the driver reads its items from the control and picks
/// one, the item's own action running as a person's pick does. Outside a test copy nothing is kept and the menu pops up.
/// The window is built deferred and never ordered on screen. The tests turn process-wide switches (`BuiltMenus.keeping`,
/// the press-pick's arming), so they run one at a time.
@Suite(.serialized)
@MainActor
struct BuiltMenuCaptureTests {
    /// While the driver listens: the menu shown below the button is kept, never popped up, found from the button and
    /// picked; the control is told the menu closed.
    @Test func aMenuBuiltInAnActionIsKeptAndPickedWithoutShowingIt() async throws {
        // Arrange
        let (window, button) = Self.windowWithButton()
        defer { window.close() }
        let picked = Picked()
        let menu = Self.menu(target: picked)
        let popped = Popped()
        let presenter = PopUpMenuPresenter { _, _ in popped.count += 1 }
        let element = try #require(AccessibilityElement(button))
        let wasKeeping = BuiltMenus.keeping
        BuiltMenus.keeping = true
        let closed = Closed()

        // Act
        presenter.show(menu, below: button) { closed.count += 1 }
        let found = MenuCapture.menu(of: element, in: [window])
        BuiltMenus.keeping = wasKeeping
        found.map(MenuCapture.validate)
        found?.performActionForItem(at: 0)
        await Self.nextMainTurn()
        BuiltMenus.forget()

        // Assert
        #expect(found === menu)
        #expect(found?.items.first?.isEnabled == true)
        #expect(picked.count == 1)
        #expect(popped.count == 0)
        #expect(closed.count == 1)
    }

    /// N28L-20: the driver's press-pick (`MenuBuiltAtPress`) waits for the menu a press builds at AppKit's pop-up call,
    /// but in a test copy the presenter keeps the menu instead of popping it up, so the call window's device chevrons
    /// "built no menu within 5 s". The kept menu is offered to the press-pick on the turn the pop-up would come, before
    /// the control is told the menu closed. The offer is the presenter's own (the real press-pick is never armed here: it
    /// would take the menus other suites show in this process). Mistake: the kept menu is never offered.
    @Test func theKeptMenuIsOfferedToThePressPickOnThePopUpsTurn() async throws {
        // Arrange
        let (window, button) = Self.windowWithButton()
        defer { window.close() }
        let picked = Picked()
        let menu = Self.menu(target: picked)
        let steps = Steps()
        let presenter = PopUpMenuPresenter(pop: { _, _ in }, offer: { offered in
            steps.names.append(offered === menu ? "offered" : "offered another menu")
            return true
        })
        let wasKeeping = BuiltMenus.keeping
        BuiltMenus.keeping = true

        // Act
        presenter.show(menu, below: button) { steps.names.append("closed") }
        let beforeTheTurn = steps.names
        await Self.nextMainTurn()
        BuiltMenus.keeping = wasKeeping
        BuiltMenus.forget()

        // Assert
        #expect(beforeTheTurn.isEmpty)
        #expect(steps.names == ["offered", "closed"])
        #expect(picked.count == 0)
    }

    /// Outside a test copy the presenter pops the menu up on the next turn, and nothing is kept for the control.
    @Test func outsideATestCopyTheMenuPopsUpAndNothingIsKept() async throws {
        // Arrange
        let (window, button) = Self.windowWithButton()
        defer { window.close() }
        let picked = Picked()
        let menu = Self.menu(target: picked)
        let popped = Popped()
        let presenter = PopUpMenuPresenter { _, _ in popped.count += 1 }
        let element = try #require(AccessibilityElement(button))

        // Act
        presenter.show(menu, below: button)
        await Self.nextMainTurn()
        let found = MenuCapture.menu(of: element, in: [window])

        // Assert
        #expect(!BuiltMenus.keeping)
        #expect(popped.count == 1)
        #expect(found == nil)
        #expect(picked.count == 0)
    }

    /// A borderless window holding one button.
    private static func windowWithButton() -> (NSWindow, NSButton) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 200), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        let button = NSButton(title: "More", target: nil, action: nil)
        button.setAccessibilityIdentifier("more")
        button.frame = CGRect(x: 20, y: 20, width: 80, height: 30)
        content.addSubview(button)
        window.contentView = content
        return (window, button)
    }

    /// A menu of one item whose action reaches `target`.
    private static func menu(target: Picked) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let item = NSMenuItem(title: "Show Keypad", action: #selector(Picked.pick(_:)), keyEquivalent: "")
        item.target = target
        menu.addItem(item)
        return menu
    }

    /// Returns after the main queue's next turn, where the presenter's deferred work runs.
    private static func nextMainTurn() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async {
                done.resume()
            }
        }
    }
}

/// Counts picks of its item.
@MainActor
private final class Picked: NSObject {
    /// Picks so far.
    var count = 0

    /// The item's action.
    @objc func pick(_ sender: Any?) {
        count += 1
    }
}

/// Counts pop-ups.
@MainActor
private final class Popped {
    /// Pop-ups so far.
    var count = 0
}

/// Counts closings.
@MainActor
private final class Closed {
    /// Closings so far.
    var count = 0
}

/// What a presenter did, in order.
@MainActor
private final class Steps {
    /// The steps so far.
    var names: [String] = []
}
