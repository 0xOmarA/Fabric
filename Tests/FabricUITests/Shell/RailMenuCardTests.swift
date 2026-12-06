import AppKit
import Testing

@testable import FabricUI

/// The rail's account, Create and own-avatar menus and the list's scope menu open as Slack's opaque menu card, drawn in
/// the window over its content, never the system's glass menu whose rows let the sidebar's names and banners show
/// through (A67); the card keeps what the system's menu showed: the chosen account's check mark, its unread count, and
/// the user ID read after the name.
@MainActor
@Suite(.serialized)
struct RailMenuCardTests {
    /// A window with the rail at its leading edge and room for a card beside it.
    static func window(with rail: RailView) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: -4000, y: -4000, width: 700, height: 600), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 700, height: 600))
        window.contentView = content
        rail.frame = CGRect(x: 0, y: 0, width: 72, height: 600)
        content.addSubview(rail)
        rail.layoutSubtreeIfNeeded()
        return window
    }

    /// A menu of `titles`, each with an action so it is enabled.
    static func menu(_ titles: [String]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for title in titles {
            menu.addItem(NSMenuItem(title: title, action: #selector(NSText.selectAll(_:)), keyEquivalent: ""))
        }
        return menu
    }

    /// The account tile, the + and the own avatar each open their menu as a card, the tile showing its open menu until
    /// the card closes: the account menu under its tile, leading edges aligned; the Create and profile menus beside
    /// their tiles.
    @Test func theRailsMenusOpenAsCardsAtTheirTiles() throws {
        // Arrange
        let rail = RailView()
        let window = Self.window(with: rail)
        rail.accountMenu = { Self.menu(["Add Account…", "Settings…"]) }
        rail.createMenu = { Self.menu(["New Message", "New Group or Room…"]) }
        rail.profileMenu = { Self.menu(["View Profile", "Sign Out"]) }
        let content = try #require(window.contentView)

        // Act
        var seen: [(titles: [String], open: Bool, card: CGRect, tile: CGRect, closed: Bool)] = []
        for tile in [rail.accountTile, rail.createTile, rail.profileTile] {
            tile.performClick(nil)
            let card = try #require(MenuCard.showing(in: window), "no card from \(tile.kind)")
            let titles = card.view.cardMenu.items.map(\.title)
            let open = tile.isMenuOpen
            let frame = card.view.frame
            card.close(.cancelled)
            seen.append((titles, open, frame, content.convert(tile.bounds, from: tile), !tile.isMenuOpen))
        }
        window.close()

        // Assert
        #expect(seen.map(\.titles) == [["Add Account…", "Settings…"], ["New Message", "New Group or Room…"], ["View Profile", "Sign Out"]])
        #expect(seen.allSatisfy { $0.open && $0.closed }, "\(seen.map { ($0.open, $0.closed) })")
        let account = seen[0]
        #expect(abs(account.card.minX - account.tile.minX) <= 0.5, "\(account.card) under \(account.tile)")
        #expect(account.card.maxY <= account.tile.minY, "\(account.card) under \(account.tile)")
        #expect(seen[1].card.minX >= seen[1].tile.maxX && seen[2].card.minX >= seen[2].tile.maxX)
    }

    /// The account menu's card keeps the system menu's marks: the window's account checked and an account's unread count
    /// after its name; VoiceOver reads its name, its count and its user ID, as it read the system's menu row.
    @Test func anAccountRowKeepsItsCheckItsCountAndItsUserID() throws {
        // Arrange
        let rail = RailView()
        let window = Self.window(with: rail)
        let item = NSMenuItem(title: "Alice", action: #selector(NSText.selectAll(_:)), keyEquivalent: "")
        item.subtitle = "@alice:example.org"
        item.state = .on
        item.badge = NSMenuItemBadge(count: 3)
        let plain = NSMenuItem(title: "Add Account…", action: #selector(NSText.selectAll(_:)), keyEquivalent: "")
        rail.accountMenu = {
            let menu = NSMenu()
            menu.autoenablesItems = false
            [item, plain].forEach(menu.addItem)
            return menu
        }

        // Act
        rail.accountTile.performClick(nil)
        let card = try #require(MenuCard.showing(in: window))
        let trailing = (MenuCardLayout.trailing(of: item), MenuCardLayout.trailing(of: plain))
        let spoken = (card.view.accessibilityChildren() ?? []).compactMap { ($0 as? NSAccessibilityElement)?.accessibilityLabel() }
        card.close(.cancelled)
        window.close()

        // Assert
        #expect(trailing.0 == "3  ✓" && trailing.1 == nil, "\(trailing)")
        #expect(spoken == ["Alice, 3, @alice:example.org", "Add Account…"], "\(spoken)")
    }

    /// The list's scope name opens its menu as a card under itself, out past its leading edge as Slack's opens, and a
    /// second press while it shows answers with the card already there.
    @Test func theScopeNameOpensItsMenuAsACard() throws {
        // Arrange
        let window = NSWindow(contentRect: CGRect(x: -4000, y: -4000, width: 600, height: 600), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 600, height: 600))
        window.contentView = content
        let button = ListScopeButton(frame: CGRect(x: 80, y: 540, width: 160, height: 28))
        content.addSubview(button)
        button.scopeMenu = { Self.menu(["Invite People…", "Settings…"]) }

        // Act
        let pressed = button.accessibilityPerformPress()
        let card = MenuCard.showing(in: window)
        let frame = card?.view.frame ?? .zero
        card?.close(.cancelled)
        window.close()

        // Assert
        #expect(pressed && card != nil)
        #expect(abs(frame.minX - (button.frame.minX - ListScopeButton.menuLead)) <= 0.5 && frame.maxY <= button.frame.minY, "\(frame) under \(button.frame)")
    }
}
