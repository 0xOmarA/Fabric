import AppKit
import FabricComponents
import Testing

@testable import FabricUI

/// The account menu as Slack draws it beside the rail's own avatar: the person's header, its photo making no symbol
/// column, the status field under it with no separator, and the rows at the plain inset.
@MainActor
@Suite(.serialized)
struct MenuCardAccountTests {
    /// An action of no standard command, so macOS gives its items no symbol of their own.
    static let choose = Selector(("chooseSampleAccountRow:"))

    /// The profile menu in miniature: the header with two lines under the name, the status field, two rows, a
    /// separator and Sign Out.
    static func menu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let head = NSMenuItem(title: "Sam", action: nil, keyEquivalent: "")
        head.subtitle = "@sam:example.org\nOnline"
        head.image = NSImage(size: NSSize(width: MenuCard.personAvatar, height: MenuCard.personAvatar))
        head.identifier = MenuCard.person
        head.isEnabled = false
        menu.addItem(head)
        let status = NSMenuItem(title: "Status…", action: choose, keyEquivalent: "")
        status.identifier = MenuCard.statusField
        menu.addItem(status)
        menu.addItem(NSMenuItem(title: "View Profile", action: choose, keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Settings…", action: choose, keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Sign Out…", action: choose, keyEquivalent: ""))
        return menu
    }

    /// The header holds its name and both lines, the status field its box and the gap under it, each row 28 pt and the
    /// separator 17; the titles start at the plain inset although the header shows a photo.
    @Test func theAccountMenuIsLaidOutAsSlacks() {
        // Arrange
        let menu = Self.menu()

        // Act
        let rows = MenuCardLayout.rows(of: menu).map(\.frame)

        // Assert
        #expect(rows.map(\.minY) == [12, 92.25, 140.75, 168.75, 196.75, 213.75], "\(rows)")
        #expect(rows.map(\.height) == [80.25, 48.5, 28, 28, 17, 28], "\(rows)")
        #expect(MenuCardLayout.titleInset(of: menu) == AppKitMenuCardSurface.plainTitleInset)
    }

    /// With one line under the name, the header is Slack's: the name, its presence line and the gap to the field.
    @Test func aHeaderWithOneLineIsSlacksHeight() {
        // Act
        let height = AppKitMenuCardSurface.personHeight(lines: 1)

        // Assert
        #expect(height == 62.25)
    }
}
