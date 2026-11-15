import AppKit
import FabricUI
import Testing

/// The call window's pop-up menus (More, the device chevrons) open after the press that asked for them returned, so an
/// Accessibility press on the button is answered at once instead of waiting inside the menu's tracking loop (found on
/// the real bundle: the acceptance row G5's press on More timed out with `kAXErrorCannotComplete`).
@MainActor
@Suite
struct PopUpMenuPresenterTests {
    /// Showing a menu opens nothing during the call itself; the menu opens on the main queue's next turn.
    @Test func theMenuOpensOnlyAfterTheCallReturns() async {
        // Arrange
        let opened = OpenedMenus()
        let presenter = PopUpMenuPresenter { menu, _ in opened.titles.append(menu.title) }
        let menu = NSMenu(title: "More")

        // Act
        presenter.show(menu, below: NSView())
        let duringTheCall = opened.titles
        await withCheckedContinuation { (turn: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { turn.resume() }
        }

        // Assert
        #expect(duringTheCall.isEmpty)
        #expect(opened.titles == ["More"])
    }

    /// The caller hears that the menu closed once the pop-up returned, which it does when the menu has closed, and not
    /// before: never during the call that asked for the menu.
    @Test func theCallerHearsTheMenuCloseOnceThePopUpReturned() async {
        // Arrange
        let opened = OpenedMenus()
        let presenter = PopUpMenuPresenter { menu, _ in opened.titles.append(menu.title) }

        // Act
        presenter.show(NSMenu(title: "More"), below: NSView()) { opened.titles.append("closed") }
        let duringTheCall = opened.titles
        await withCheckedContinuation { (turn: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { turn.resume() }
        }

        // Assert
        #expect(duringTheCall.isEmpty)
        #expect(opened.titles == ["More", "closed"])
    }
}

/// The menus a presenter opened.
@MainActor
private final class OpenedMenus {
    /// Their titles, in order.
    var titles: [String] = []
}
