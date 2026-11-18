import AppKit
import FabricPlatform
import FabricTestScratchTesting
import Foundation
import Testing

/// The in-app driver's `press-pick` takes the menu a control builds when it is pressed, at AppKit's pop-up call, and
/// performs the wanted item as a person's pick does, without showing the menu: only while armed, only the first menu,
/// only an enabled item, after the app's own validation; `pressed-menu` reports what happened. No test here lets a menu
/// track: the pop-up is called only once the replacements are read back in place and the catch is armed.
@MainActor
@Suite(.serialized)
struct MenuBuiltAtPressTests {
    /// The target of the menus' items, which records the titles it was sent.
    @MainActor
    final class Picks: NSObject {
        var titles: [String] = []

        @objc func chosen(_ sender: NSMenuItem) {
            titles.append(sender.title)
        }
    }

    /// A delegate that fills its menu only when asked to bring it up to date, as SwiftUI's menus do.
    @MainActor
    final class LateFill: NSObject, NSMenuDelegate {
        let picks: Picks

        init(_ picks: Picks) {
            self.picks = picks
        }

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            for title in ["Add Email Address…", "Add Phone Number…"] {
                let item = NSMenuItem(title: title, action: #selector(Picks.chosen(_:)), keyEquivalent: "")
                item.target = picks
                menu.addItem(item)
            }
        }
    }

    /// A menu of `titles` whose items send to `picks`.
    static func menu(_ titles: [String], _ picks: Picks) -> NSMenu {
        let menu = NSMenu(title: "Add")
        menu.autoenablesItems = false
        for title in titles {
            let item = NSMenuItem(title: title, action: #selector(Picks.chosen(_:)), keyEquivalent: "")
            item.target = picks
            menu.addItem(item)
        }
        return menu
    }

    /// The driver's answer to `pressed-menu`.
    static func pressedMenu() -> SuiteDriverCommands.Answer {
        let pid = ProcessInfo.processInfo.processIdentifier
        return SuiteDriverCommands.answer(["pressed-menu", String(pid)], pid: pid) { NSApplication.shared }.answer
    }

    /// Unarmed, every menu is declined and so goes to AppKit unchanged; the driver reports that no press-pick was asked.
    @Test func anUnarmedCatchDeclinesEveryMenu() {
        // Arrange
        MenuBuiltAtPress.reset()
        let picks = Picks()
        let menu = Self.menu(["Add Email Address…"], picks)

        // Act
        let taken = MenuBuiltAtPress.offer(menu)
        let answer = Self.pressedMenu()

        // Assert
        #expect(taken == nil)
        #expect(picks.titles.isEmpty)
        #expect(answer.status == 4)
        #expect(answer.err == "no press-pick was asked for\n")
    }

    /// Armed, the first menu is taken after the app brought it up to date: the wanted item is performed once, the pop-up
    /// answers that an item was chosen, and the driver lists the menu's titles; a second menu goes to AppKit.
    @Test func theFirstMenuAfterThePressIsTakenAndItsItemPerformed() throws {
        // Arrange
        MenuBuiltAtPress.reset()
        let picks = Picks()
        let fill = LateFill(picks)
        let menu = NSMenu(title: "Add")
        menu.delegate = fill
        MenuBuiltAtPress.arm(titles: ["Add Email Address…"], control: "AXMenuButton “Add Email or Phone Number”")
        let waiting = Self.pressedMenu()

        // Act
        let taken = MenuBuiltAtPress.offer(menu)
        let second = MenuBuiltAtPress.offer(Self.menu(["Add Email Address…"], picks))
        let answer = Self.pressedMenu()

        // Assert
        #expect(waiting.status == 3)
        #expect(waiting.err == "pressing AXMenuButton “Add Email or Phone Number” has built no menu yet\n")
        #expect(taken == true)
        #expect(second == nil)
        #expect(picks.titles == ["Add Email Address…"])
        #expect(answer.status == 0)
        let line = try #require(answer.out.data(using: .utf8))
        let read = try #require(try JSONSerialization.jsonObject(with: line) as? [String: Any])
        #expect(read["item"] as? String == "Add Email Address…")
        #expect(read["items"] as? [String] == ["Add Email Address…", "Add Phone Number…"])
        #expect(read["control"] as? String == "AXMenuButton “Add Email or Phone Number”")
    }

    /// A disabled item and a missing one are not performed; the pop-up answers that nothing was chosen, as when a person
    /// dismisses the menu, and the driver says which, with the titles it found.
    @Test func aDisabledOrMissingItemIsNotPerformed() throws {
        // Arrange
        MenuBuiltAtPress.reset()
        let picks = Picks()
        let disabled = Self.menu(["Add Email Address…", "Add Phone Number…"], picks)
        try checked(0, of: disabled.items, "the menu's items").isEnabled = false

        // Act
        MenuBuiltAtPress.arm(titles: ["Add Email Address…"], control: "the button")
        let refused = MenuBuiltAtPress.offer(disabled)
        let disabledAnswer = Self.pressedMenu()
        MenuBuiltAtPress.arm(titles: ["Add Fax Number…"], control: "the button")
        let missing = MenuBuiltAtPress.offer(Self.menu(["Add Email Address…", "Add Phone Number…"], picks))
        let missingAnswer = Self.pressedMenu()

        // Assert
        #expect(refused == false)
        #expect(missing == false)
        #expect(picks.titles.isEmpty)
        #expect(disabledAnswer.status == 4)
        #expect(disabledAnswer.err == "the menu pressing the button built: the menu item Add Email Address… is disabled\n")
        #expect(missingAnswer.status == 4)
        #expect(missingAnswer.err == "the menu pressing the button built: no menu item Add Fax Number…; found [\"Add Email Address…\", \"Add Phone Number…\"]\n")
    }

    /// An item of a submenu is reached by its titles in turn, the submenu brought up to date before it is read.
    @Test func aSubmenuItemIsReachedByItsTitles() {
        // Arrange
        MenuBuiltAtPress.reset()
        let picks = Picks()
        let fill = LateFill(picks)
        let sub = NSMenu(title: "More")
        sub.delegate = fill
        let menu = Self.menu(["Other"], picks)
        let more = NSMenuItem(title: "More", action: nil, keyEquivalent: "")
        more.submenu = sub
        menu.addItem(more)
        MenuBuiltAtPress.arm(titles: ["More", "Add Phone Number…"], control: "the button")

        // Act
        let taken = MenuBuiltAtPress.offer(menu)

        // Assert
        #expect(taken == true)
        #expect(picks.titles == ["Add Phone Number…"])
    }

    /// Arming puts the replacements of AppKit's three pop-up calls in place, and a pop-up called while armed returns at
    /// once with the item chosen, without tracking. The pop-up is called only after the replacements are read back.
    @Test func aPopUpWhileArmedReturnsAtOnceWithTheItemChosen() throws {
        // Arrange
        MenuBuiltAtPress.reset()
        let picks = Picks()
        let menu = Self.menu(["Add Email Address…", "Add Phone Number…"], picks)
        MenuBuiltAtPress.arm(titles: ["Add Phone Number…"], control: "the button")
        try #require(MenuPopUpIsland.inPlace)

        // Act
        let chosen = menu.popUp(positioning: nil, at: .zero, in: nil)

        // Assert
        #expect(chosen == true)
        #expect(picks.titles == ["Add Phone Number…"])
        #expect(Self.pressedMenu().status == 0)
    }
}
