import AppKit
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// A menu card's sections as Slack draws its Filter and sort card: a heading over its options, the chosen option in
/// `link` ink after Slack's check rather than a trailing check mark, a submenu as wide as its menu asks, and the card a
/// glyph button opens 10 pt under the button with its first title where the glyph's ink starts.
@MainActor
@Suite(.serialized)
struct MenuCardSectionsTests {
    /// A borderless window whose content holds a plain view at `anchor` to open cards from.
    static func window(anchor: CGRect) -> (window: NSWindow, anchor: NSView) {
        let window = NSWindow(contentRect: CGRect(x: -4000, y: -4000, width: 900, height: 600), styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: CGRect(x: 0, y: 0, width: 900, height: 600))
        window.contentView = content
        let view = NSView(frame: anchor)
        content.addSubview(view)
        return (window, view)
    }

    /// An action of no standard command, so macOS gives its items no symbol of their own (it gives Select All one).
    static let choose = Selector(("chooseSampleOption:"))

    /// An option titled `title`, enabled, chosen when `chosen`.
    static func option(_ title: String, chosen: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: Self.choose, keyEquivalent: "")
        item.identifier = MenuCard.option
        item.state = chosen ? .on : .off
        return item
    }

    /// Slack's "Filter conversations by:" section: its heading, then Unreads, chosen, and All.
    static func section() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        [MenuCard.headingItem("Filter conversations by:"), option("Unreads", chosen: true), option("All", chosen: false)].forEach(menu.addItem)
        return menu
    }

    /// The heading is a 24 pt row under the card's 12 pt top, the options Slack's 28 pt rows under it; ↓ lands on the
    /// first option, never the heading, and pressing the heading neither chooses it nor closes the card.
    @Test func aHeadingIsAShortRowThatIsNeverHighlightedOrChosen() throws {
        // Arrange
        let (window, anchor) = Self.window(anchor: CGRect(x: 200, y: 520, width: 28, height: 28))
        let menu = Self.section()

        // Act
        let rows = MenuCardLayout.rows(of: menu).map(\.frame)
        let card = try #require(MenuCard.show(menu, from: anchor, placement: .belowGlyph))
        let down = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125))
        let handled = card.view.key(down)
        let highlighted = card.view.highlighted
        card.view.choose(0)
        let stillShown = card.isShown
        card.close(.cancelled)
        window.close()

        // Assert
        #expect(rows.map(\.minY) == [12, 36, 64] && rows.map(\.height) == [24, 28, 28], "\(rows)")
        #expect(handled && highlighted == 1 && stillShown)
    }

    /// Slack's History card (audit/dms-history): the "Recent" heading's 24 pt row under the 12 pt top, then a 32 pt row
    /// for each recent conversation; a card opened from the title bar keeps its top-leading corner where it was asked,
    /// above the content's layout.
    @Test func recentRowsAreSlacksHistoryRowsAndTheCardHangsFromTheTitleBar() throws {
        // Arrange
        let (window, anchor) = Self.window(anchor: CGRect(x: 200, y: 520, width: 28, height: 28))
        let menu = NSMenu()
        menu.addItem(MenuCard.headingItem("Recent"))
        for title in ["all-omars-workspace", "design-reference"] {
            let item = NSMenuItem(title: title, action: Self.choose, keyEquivalent: "")
            item.identifier = MenuCard.recent
            menu.addItem(item)
        }

        // Act
        let rows = MenuCardLayout.rows(of: menu).map(\.frame)
        let card = try #require(MenuCard.show(menu, from: anchor, placement: .fromTitleBar(NSPoint(x: 300, y: 590)), least: 360))
        let frame = card.view.frame
        card.close(.cancelled)
        window.close()

        // Assert
        #expect(rows.map(\.minY) == [12, 36, 68] && rows.map(\.height) == [24, 32, 32], "\(rows)")
        #expect(frame.minX == 300 && frame.maxY == 590 && frame.width == 360, "\(frame)")
    }

    /// The chosen option has no trailing check mark, where any other chosen item keeps it; in dark it draws Slack's check
    /// in `link` ink in the 16 pt box 4 pt in, and the unchosen option leaves that box empty.
    @Test func theChosenOptionDrawsSlacksCheckBeforeItsTitle() throws {
        // Arrange
        let menu = Self.section()
        let account = NSMenuItem(title: "Alice", action: Self.choose, keyEquivalent: "")
        account.state = .on
        let view = MenuCardView(menu: menu)
        view.frame = CGRect(origin: .zero, size: view.fittingSize)
        view.appearance = NSAppearance(named: .darkAqua)
        let link = FabricColor.resolved(.link, in: .dark).color.usingColorSpace(.sRGB)

        // Act
        let option = try checked(1, of: menu.items, "second menu option")
        let trailing = (MenuCardLayout.trailing(of: option), MenuCardLayout.trailing(of: account))
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: view))
        let rows = view.rows.map(\.frame)
        let inBox = { (row: CGRect) -> [SRGBValue] in
            stride(from: 4.0, to: 20, by: 0.5).flatMap { x in
                stride(from: row.midY - 8, to: row.midY + 8, by: 0.5).map { y in grid.colour(atPoint: CGPoint(x: x, y: y)) }
            }
        }
        let isLink = { (pixel: SRGBValue) -> Bool in
            guard let link else { return false }
            return abs(pixel.red - link.redComponent) < 0.06 && abs(pixel.green - link.greenComponent) < 0.06 && abs(pixel.blue - link.blueComponent) < 0.06
        }
        let chosen = try checked(1, of: rows, "checked option")
        let unchosen = try checked(2, of: rows, "unchecked option")
        let fill = grid.colour(atPoint: CGPoint(x: 12, y: unchosen.midY - 10))

        // Assert
        #expect(trailing.0 == nil && trailing.1 == "✓", "\(trailing)")
        #expect(inBox(chosen).contains(where: isLink), "no link ink in the chosen option's check box")
        #expect(inBox(unchosen).allSatisfy { $0 == fill }, "the unchosen option drew in its check box")
    }

    /// A row with a submenu draws Slack's arrow centred in a 15 pt square 24 pt in from the trailing edge, in dark in
    /// `menuCardHeading` ink, and its hint ends where the square starts: the hint's ink stops within 2 pt before it and
    /// the arrow's 4 x 7 pt ink sits in its middle.
    @Test func aSubmenuRowDrawsSlacksArrowRightAfterItsHint() throws {
        // Arrange
        let menu = NSMenu()
        let row = NSMenuItem(title: "Filter and sort\tAll", action: nil, keyEquivalent: "")
        row.submenu = Self.section()
        menu.addItem(row)
        let view = MenuCardView(menu: menu)
        view.frame = CGRect(origin: .zero, size: view.fittingSize)
        view.appearance = NSAppearance(named: .darkAqua)
        let heading = try #require(FabricColor.resolved(.menuCardHeading, in: .dark).color.usingColorSpace(.sRGB))

        // Act
        let grid = try PixelGrid(GalleryRenderer.bitmap(of: view))
        let frame = try #require(view.rows.first).frame
        let fill = grid.colour(atPoint: CGPoint(x: 12, y: frame.minY + 2))
        let slot = CGRect(x: view.bounds.width - 24 - 15, y: frame.midY - 7.5, width: 15, height: 15)
        let ink = { (x: CGFloat) -> [SRGBValue] in
            stride(from: frame.minY + 4, to: frame.maxY - 4, by: 0.5).map { grid.colour(atPoint: CGPoint(x: x, y: $0)) }.filter { $0 != fill }
        }
        let hint = stride(from: slot.minX - 20, to: slot.minX + 2, by: 0.5).filter { !ink($0).isEmpty }
        let arrow = stride(from: slot.minX + 2, to: slot.maxX + 4, by: 0.5).filter { !ink($0).isEmpty }
        let inHeadingInk = arrow.flatMap(ink).contains {
            abs($0.red - heading.redComponent) < 0.06 && abs($0.green - heading.greenComponent) < 0.06 && abs($0.blue - heading.blueComponent) < 0.06
        }

        // Assert
        let hintEnd = try #require(hint.last)
        #expect(hintEnd < slot.minX && hintEnd >= slot.minX - 2, "the hint's ink ends at \(hintEnd), the arrow's square starts at \(slot.minX)")
        #expect((arrow.first ?? 0) >= slot.minX + 4.5 && (arrow.last ?? .infinity) <= slot.maxX - 4.5, "the arrow's ink spans \(arrow)")
        #expect(inHeadingInk, "no heading ink in the arrow")
    }

    /// A submenu's card is its least 220 pt unless its menu asks for more, as Slack's Filter and sort submenu keeps
    /// Slack's 300.
    @Test func aSubmenuIsAsWideAsItsMenuAsks() {
        // Arrange
        let plain = Self.section()
        let wide = Self.section()
        wide.minimumWidth = 300

        // Act
        let widths = (MenuCardLayout.width(of: plain, least: 220), MenuCardLayout.width(of: wide, least: 220))

        // Assert
        #expect(widths == (220, 300), "\(widths)")
    }

    /// A glyph button opens its card 10 pt under itself, the first title 4 pt inside the button's leading edge: the
    /// card 20 pt before the button for plain titles, 48 pt before it where titles follow symbols.
    @Test func aGlyphButtonOpensItsCardUnderItWithTheTitlesAtItsInk() throws {
        // Arrange
        let (window, anchor) = Self.window(anchor: CGRect(x: 200, y: 520, width: 28, height: 28))
        let symbols = Self.section()
        let second = try checked(1, of: symbols.items, "menu item with a glyph")
        second.image = NSImage(size: NSSize(width: 20, height: 20))

        // Act
        let plainCard = try #require(MenuCard.show(Self.section(), from: anchor, placement: .belowGlyph))
        let plain = plainCard.view.frame
        plainCard.close(.cancelled)
        let symbolCard = try #require(MenuCard.show(symbols, from: anchor, placement: .belowGlyph))
        let withSymbols = symbolCard.view.frame
        symbolCard.close(.cancelled)
        window.close()

        // Assert
        #expect(plain.minX == 180 && plain.maxY == 510, "\(plain)")
        #expect(withSymbols.minX == 152 && withSymbols.maxY == 510, "\(withSymbols)")
    }
}
